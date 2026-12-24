//! Permanent SQLite WAL + FTS5 persistence layer (`TDR-AGENTS-003` / `EXP-003`).
//!
//! Uses `rusqlite` (`=0.32.1`, `bundled`, `backup`) with:
//! - `PRAGMA journal_mode = WAL`
//! - `PRAGMA synchronous = FULL`
//! - `PRAGMA foreign_keys = ON`
//! - `FTS5` (`unicode61 remove_diacritics 2`) for scoped knowledge search
//! - Online WAL-safe backup via `rusqlite::backup::Backup` with `PRAGMA integrity_check`
//! - Zero-loss automatic migration from interim `store.json`

use std::fs;
use std::path::{Path, PathBuf};
use std::time::Duration;

use rusqlite::{backup::Backup, params, Connection};

use crate::persistence::{
    load_legacy_json_checked, now_ms, PersistedStore, PersistenceHealth, CURRENT_SCHEMA_VERSION,
};

pub const SQLITE_FILENAME: &str = "runtime.sqlite";
pub const SQLITE_BACKUP_FILENAME: &str = "runtime.sqlite.bak";
pub const SQLITE_SCHEMA_VERSION: u32 = 4;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BackupReport {
    pub path: String,
    pub bytes: u64,
    pub integrity_ok: bool,
    pub created_at_ms: u64,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FtsHit {
    pub doc_id: String,
    pub title: String,
    pub scope: String,
    pub owner_id: String,
}

pub fn sqlite_path(state_dir: &Path) -> PathBuf {
    state_dir.join(SQLITE_FILENAME)
}

fn open_configured(path: &Path) -> rusqlite::Result<Connection> {
    let conn = Connection::open(path)?;
    conn.execute_batch(
        "PRAGMA journal_mode = WAL;
         PRAGMA synchronous = FULL;
         PRAGMA foreign_keys = ON;
         PRAGMA busy_timeout = 5000;",
    )?;
    Ok(conn)
}

fn ensure_schema(conn: &Connection) -> rusqlite::Result<()> {
    conn.execute_batch(
        "CREATE TABLE IF NOT EXISTS schema_migrations (
             version INTEGER PRIMARY KEY,
             applied_at_ms INTEGER NOT NULL
         );
         CREATE TABLE IF NOT EXISTS kv_state (
             key TEXT PRIMARY KEY,
             value_json TEXT NOT NULL,
             updated_at_ms INTEGER NOT NULL
         );
         CREATE TABLE IF NOT EXISTS agents (
             id TEXT PRIMARY KEY,
             name TEXT NOT NULL,
             role TEXT NOT NULL,
             workspace_id TEXT NOT NULL,
             availability TEXT NOT NULL,
             revision INTEGER NOT NULL,
             updated_at_ms INTEGER NOT NULL
         );
         CREATE TABLE IF NOT EXISTS knowledge_docs (
             id TEXT PRIMARY KEY,
             title TEXT NOT NULL,
             scope TEXT NOT NULL,
             owner_id TEXT NOT NULL,
             source_authority TEXT NOT NULL,
             content_hash TEXT NOT NULL,
             revision INTEGER NOT NULL,
             deleted INTEGER NOT NULL DEFAULT 0,
             updated_at_ms INTEGER NOT NULL
         );
         CREATE VIRTUAL TABLE IF NOT EXISTS knowledge_fts USING fts5(
             doc_id UNINDEXED,
             title,
             content,
             scope UNINDEXED,
             owner_id UNINDEXED,
             tokenize = 'unicode61 remove_diacritics 2'
         );
         CREATE TABLE IF NOT EXISTS conversations (
             id TEXT PRIMARY KEY,
             agent_id TEXT NOT NULL,
             workspace_id TEXT NOT NULL,
             title TEXT NOT NULL,
             archived INTEGER NOT NULL DEFAULT 0,
             updated_at_ms INTEGER NOT NULL
         );
         CREATE TABLE IF NOT EXISTS messages (
             id TEXT PRIMARY KEY,
             conversation_id TEXT NOT NULL,
             role TEXT NOT NULL,
             content TEXT NOT NULL,
             created_at_ms INTEGER NOT NULL
         );
         CREATE TABLE IF NOT EXISTS executions (
             id TEXT PRIMARY KEY,
             agent_id TEXT NOT NULL,
             workspace_id TEXT NOT NULL,
             status TEXT NOT NULL,
             provider_id TEXT NOT NULL,
             model_id TEXT NOT NULL,
             updated_at_ms INTEGER NOT NULL
         );",
    )?;
    conn.execute(
        "INSERT OR IGNORE INTO schema_migrations (version, applied_at_ms) VALUES (?1, ?2)",
        params![SQLITE_SCHEMA_VERSION, now_ms() as i64],
    )?;
    Ok(())
}

pub fn verify_integrity(path: &Path) -> bool {
    let Ok(conn) = Connection::open(path) else {
        return false;
    };
    let result: rusqlite::Result<String> =
        conn.query_row("PRAGMA integrity_check;", [], |row| row.get(0));
    matches!(result, Ok(ref s) if s.eq_ignore_ascii_case("ok"))
}

fn read_store_from_db(path: &Path) -> Result<PersistedStore, String> {
    if !verify_integrity(path) {
        return Err("sqlite integrity_check failed".to_string());
    }
    let conn = open_configured(path).map_err(|e| format!("open sqlite: {e}"))?;
    ensure_schema(&conn).map_err(|e| format!("ensure schema: {e}"))?;
    let raw: Option<String> = conn
        .query_row(
            "SELECT value_json FROM kv_state WHERE key = 'persisted_store'",
            [],
            |row| row.get(0),
        )
        .ok();
    match raw {
        Some(json) => serde_json::from_str::<PersistedStore>(&json)
            .map_err(|e| format!("deserialize persisted_store: {e}")),
        None => Ok(PersistedStore::default()),
    }
}

/// Loads persisted state from `runtime.sqlite` (WAL + FTS5), automatically migrating
/// legacy `store.json` on first boot and recovering from `runtime.sqlite.bak` on corruption.
pub fn load_sqlite_checked(state_dir: &Path) -> (PersistedStore, PersistenceHealth, Vec<String>) {
    let mut warnings = Vec::new();
    let db_path = sqlite_path(state_dir);
    let bak_path = state_dir.join(SQLITE_BACKUP_FILENAME);

    let (mut store, health) = if db_path.exists() {
        match read_store_from_db(&db_path) {
            Ok(parsed) => (parsed, PersistenceHealth::Healthy),
            Err(err) => {
                let corrupt_name = format!("{SQLITE_FILENAME}.corrupt.{}", now_ms());
                let corrupt_path = state_dir.join(corrupt_name);
                let _ = fs::rename(&db_path, &corrupt_path);
                let _ = fs::remove_file(state_dir.join(format!("{SQLITE_FILENAME}-wal")));
                let _ = fs::remove_file(state_dir.join(format!("{SQLITE_FILENAME}-shm")));
                warnings.push(format!(
                    "corrupted {SQLITE_FILENAME} ({err}) quarantined to {}",
                    corrupt_path.display()
                ));

                if bak_path.exists() {
                    match read_store_from_db(&bak_path) {
                        Ok(recovered) => {
                            let _ = fs::copy(&bak_path, &db_path);
                            warnings.push(format!("recovered state from {SQLITE_BACKUP_FILENAME}"));
                            (recovered, PersistenceHealth::RecoveredFromBackup)
                        }
                        Err(_) => {
                            warnings.push(
                                "no valid sqlite backup available; initialized clean store"
                                    .to_string(),
                            );
                            (
                                PersistedStore::default(),
                                PersistenceHealth::CorruptedQuarantined,
                            )
                        }
                    }
                } else {
                    warnings
                        .push("no sqlite backup available; initialized clean store".to_string());
                    (
                        PersistedStore::default(),
                        PersistenceHealth::CorruptedQuarantined,
                    )
                }
            }
        }
    } else if state_dir.join("store.json").exists() || state_dir.join("store.json.bak").exists() {
        // Zero-loss automatic migration from interim JSON store into SQLite WAL + FTS5.
        let (legacy, legacy_health, mut legacy_warnings) = load_legacy_json_checked(state_dir);
        warnings.append(&mut legacy_warnings);
        if let Err(e) = save_sqlite(state_dir, &legacy) {
            warnings.push(format!("failed to write migrated sqlite database: {e}"));
        } else {
            warnings
                .push("migrated legacy store.json into runtime.sqlite (WAL + FTS5)".to_string());
        }
        (legacy, legacy_health)
    } else {
        (PersistedStore::default(), PersistenceHealth::Healthy)
    };

    store.schema_version = CURRENT_SCHEMA_VERSION;
    (store, health, warnings)
}

/// Persists the full store atomically inside a SQLite WAL transaction, updates
/// normalized tables + FTS5 index, and refreshes `runtime.sqlite.bak` via online backup.
pub fn save_sqlite(state_dir: &Path, store: &PersistedStore) -> std::io::Result<()> {
    fs::create_dir_all(state_dir)?;
    let db_path = sqlite_path(state_dir);
    let mut conn = open_configured(&db_path).map_err(std::io::Error::other)?;
    ensure_schema(&conn).map_err(std::io::Error::other)?;

    let snapshot_json = serde_json::to_string(store)
        .map_err(|e| std::io::Error::new(std::io::ErrorKind::InvalidData, e))?;
    let ts = now_ms() as i64;

    let tx = conn.transaction().map_err(std::io::Error::other)?;

    tx.execute(
        "INSERT INTO kv_state (key, value_json, updated_at_ms)
         VALUES ('persisted_store', ?1, ?2)
         ON CONFLICT(key) DO UPDATE SET value_json = excluded.value_json, updated_at_ms = excluded.updated_at_ms",
        params![snapshot_json, ts],
    )
    .map_err(std::io::Error::other)?;

    tx.execute("DELETE FROM agents", [])
        .map_err(std::io::Error::other)?;
    for a in store.agents.values() {
        tx.execute(
            "INSERT INTO agents (id, name, role, workspace_id, availability, revision, updated_at_ms)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)",
            params![
                a.id,
                a.name,
                a.role,
                a.workspace_id,
                a.availability,
                a.revision as i64,
                a.updated_at_ms as i64
            ],
        )
        .map_err(std::io::Error::other)?;
    }

    tx.execute("DELETE FROM knowledge_docs", [])
        .map_err(std::io::Error::other)?;
    tx.execute("DELETE FROM knowledge_fts", [])
        .map_err(std::io::Error::other)?;
    for doc in store.knowledge.values() {
        tx.execute(
            "INSERT INTO knowledge_docs (id, title, scope, owner_id, source_authority, content_hash, revision, deleted, updated_at_ms)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)",
            params![
                doc.id,
                doc.title,
                doc.scope,
                doc.owner_id,
                doc.source_authority,
                doc.content_hash,
                doc.revision as i64,
                if doc.deleted { 1i64 } else { 0i64 },
                doc.updated_at_ms as i64
            ],
        )
        .map_err(std::io::Error::other)?;
        if !doc.deleted {
            tx.execute(
                "INSERT INTO knowledge_fts (doc_id, title, content, scope, owner_id)
                 VALUES (?1, ?2, ?3, ?4, ?5)",
                params![doc.id, doc.title, doc.content, doc.scope, doc.owner_id],
            )
            .map_err(std::io::Error::other)?;
        }
    }

    tx.execute("DELETE FROM conversations", [])
        .map_err(std::io::Error::other)?;
    for conv in store.conversations.values() {
        tx.execute(
            "INSERT INTO conversations (id, agent_id, workspace_id, title, archived, updated_at_ms)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
            params![
                conv.id,
                conv.agent_id,
                conv.workspace_id,
                conv.title,
                if conv.status == "archived" {
                    1i64
                } else {
                    0i64
                },
                conv.updated_at_ms as i64
            ],
        )
        .map_err(std::io::Error::other)?;
    }

    tx.execute("DELETE FROM messages", [])
        .map_err(std::io::Error::other)?;
    for msgs in store.messages.values() {
        for m in msgs {
            tx.execute(
                "INSERT INTO messages (id, conversation_id, role, content, created_at_ms)
                 VALUES (?1, ?2, ?3, ?4, ?5)",
                params![
                    m.id,
                    m.conversation_id,
                    m.role,
                    m.content,
                    m.created_at_ms as i64
                ],
            )
            .map_err(std::io::Error::other)?;
        }
    }

    tx.execute("DELETE FROM executions", [])
        .map_err(std::io::Error::other)?;
    for exec in store.executions.values() {
        tx.execute(
            "INSERT INTO executions (id, agent_id, workspace_id, status, provider_id, model_id, updated_at_ms)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)",
            params![
                exec.execution_id,
                exec.agent_id,
                exec.workspace_id,
                exec.status,
                exec.provider_id,
                exec.model_id,
                exec.created_at_ms as i64
            ],
        )
        .map_err(std::io::Error::other)?;
    }

    tx.commit().map_err(std::io::Error::other)?;

    // Refresh rolling online backup (`runtime.sqlite.bak`); never silently ignore failure (E06).
    let bak_path = state_dir.join(SQLITE_BACKUP_FILENAME);
    run_online_backup(&conn, &bak_path)
        .map_err(|e| std::io::Error::other(format!("rolling backup refresh failed: {e}")))?;
    Ok(())
}

fn run_online_backup(src: &Connection, dest_path: &Path) -> rusqlite::Result<()> {
    let mut dst = Connection::open(dest_path)?;
    let backup = Backup::new(src, &mut dst)?;
    backup.run_to_completion(100, Duration::from_millis(5), None)?;
    Ok(())
}

/// Creates a timestamped, integrity-verified online SQLite backup under `<state_dir>/backups/`.
pub fn create_verified_backup(state_dir: &Path) -> Result<BackupReport, String> {
    let db_path = sqlite_path(state_dir);
    if !db_path.exists() {
        return Err("runtime.sqlite does not exist yet".to_string());
    }
    let backups_dir = state_dir.join("backups");
    fs::create_dir_all(&backups_dir).map_err(|e| format!("create backups dir: {e}"))?;
    let ts = now_ms();
    let dest = backups_dir.join(format!("runtime-{ts}.sqlite"));

    let src = open_configured(&db_path).map_err(|e| format!("open source db: {e}"))?;
    run_online_backup(&src, &dest).map_err(|e| format!("online backup failed: {e}"))?;
    let integrity_ok = verify_integrity(&dest);
    let bytes = fs::metadata(&dest).map(|m| m.len()).unwrap_or(0);

    Ok(BackupReport {
        path: dest.display().to_string(),
        bytes,
        integrity_ok,
        created_at_ms: ts,
    })
}

/// Queries `knowledge_fts` with optional `scope` and `owner_id` isolation filters.
pub fn search_knowledge_fts(
    state_dir: &Path,
    query: &str,
    scope_filter: Option<&str>,
    owner_filter: Option<&str>,
    limit: usize,
) -> Vec<FtsHit> {
    let trimmed = query.trim();
    if trimmed.is_empty() {
        return Vec::new();
    }
    let db_path = sqlite_path(state_dir);
    if !db_path.exists() {
        return Vec::new();
    }
    let Ok(conn) = open_configured(&db_path) else {
        return Vec::new();
    };
    let escaped = trimmed.replace('"', "");
    let fts_expr = format!("\"{escaped}\"");
    let sql = "SELECT doc_id, title, scope, owner_id FROM knowledge_fts
               WHERE knowledge_fts MATCH ?1
                 AND (?2 IS NULL OR scope = ?2)
                 AND (?3 IS NULL OR owner_id = ?3)
               ORDER BY bm25(knowledge_fts)
               LIMIT ?4";
    let Ok(mut stmt) = conn.prepare(sql) else {
        return Vec::new();
    };
    let rows = stmt.query_map(
        params![fts_expr, scope_filter, owner_filter, limit as i64],
        |row| {
            Ok(FtsHit {
                doc_id: row.get(0)?,
                title: row.get(1)?,
                scope: row.get(2)?,
                owner_id: row.get(3)?,
            })
        },
    );
    match rows {
        Ok(iter) => iter.filter_map(Result::ok).collect(),
        Err(_) => Vec::new(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::persistence::{content_hash, KnowledgeDocument};

    #[test]
    fn sqlite_wal_fts5_roundtrip_and_online_backup() {
        let dir = std::env::temp_dir().join(format!("harness-sqlite-t-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);

        let mut store = PersistedStore::default();
        let body = "AbyaOS SQLite WAL and FTS5 scoped retrieval test.";
        store.knowledge.insert(
            "doc-alpha".into(),
            KnowledgeDocument {
                id: "doc-alpha".into(),
                title: "SQLite Architecture".into(),
                scope: "workspace".into(),
                owner_id: "ws-1".into(),
                source_authority: "owner".into(),
                use_as_memory: false,
                content: body.into(),
                revision: 1,
                created_at_ms: 1,
                updated_at_ms: 1,
                deleted: false,
                content_hash: content_hash(body),
            },
        );
        save_sqlite(&dir, &store).expect("save sqlite");
        assert!(sqlite_path(&dir).exists());
        assert!(verify_integrity(&sqlite_path(&dir)));

        let hits = search_knowledge_fts(&dir, "FTS5", Some("workspace"), Some("ws-1"), 5);
        assert_eq!(hits.len(), 1);
        assert_eq!(hits[0].doc_id, "doc-alpha");

        // Scope isolation: wrong owner returns 0 hits
        let isolated = search_knowledge_fts(&dir, "FTS5", Some("workspace"), Some("ws-other"), 5);
        assert!(isolated.is_empty());

        let report = create_verified_backup(&dir).expect("create backup");
        assert!(report.integrity_ok);
        assert!(report.bytes > 0);

        let (reloaded, health, _) = load_sqlite_checked(&dir);
        assert_eq!(health, PersistenceHealth::Healthy);
        assert_eq!(reloaded.knowledge.len(), 1);

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn migrates_legacy_store_json_zero_loss() {
        let dir = std::env::temp_dir().join(format!("harness-sqlite-mig-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();

        let legacy = PersistedStore {
            next_cursor: 42,
            ..PersistedStore::default()
        };
        let json = serde_json::to_string_pretty(&legacy).unwrap();
        fs::write(dir.join("store.json"), json).unwrap();

        let (loaded, health, warnings) = load_sqlite_checked(&dir);
        assert_eq!(health, PersistenceHealth::Healthy);
        assert_eq!(loaded.next_cursor, 42);
        assert!(sqlite_path(&dir).exists());
        assert!(warnings
            .iter()
            .any(|w| w.contains("migrated legacy store.json")));

        let _ = fs::remove_dir_all(&dir);
    }
}
