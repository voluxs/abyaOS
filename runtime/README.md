# abya (`abyaAgent`) — Rust Runtime (`runtime/`)

**Status:** Active (`SLICE-04` merged on `main`) — `harness-domain` remains 100% `std`-only; `harness-runtime` uses strictly owner-approved pinned crates under `TDR-AGENTS-001` through `TDR-AGENTS-005`.

## Crate Boundaries

- `crates/harness-domain`: Platform-independent persistent agent domain types (`AgentId`, `WorkspaceId`, `TaskId`, `Revision`, `AgentAvailability`, `ExecutionStatus` state machine, default-deny `CapabilityGrant` / `evaluate_access` / `evaluate_knowledge_write`, and `GraphEdge` validation). **Zero external dependencies (`std`-only).**
- `crates/harness-runtime`: Independent local daemon and orchestration engine (`supervisor.rs`, `server.rs`, `sqlite_store.rs`, `persistence.rs`, `vault.rs`, `inference.rs`, `openai_siwc.rs`).

## ADR-015 Approved Dependency Ledger (`harness-runtime` ONLY)

- **`TDR-AGENTS-002` (Approved):** `tokio = "=1.55.0"` (`rt-multi-thread`, `sync`, `time`, `macros`, `net`)
- **`TDR-AGENTS-004` (Approved):** `axum = "=0.8.9"`, `serde = "=1.0.230"`, `serde_json = "=1.0.157"`, `tokio-stream = "=0.1.19"`, `futures-util = "=0.3.34"`
- **`TDR-AGENTS-003` (Approved):** `rusqlite = "=0.32.1"` (`bundled`, `backup`) for permanent SQLite WAL + FTS5 + online backup
- **`TDR-AGENTS-001` (Approved):** `reqwest = "=0.12.28"` (`rustls-tls`, `json`, `stream`), `sha2 = "=0.10.9"`, `base64 = "=0.22.1"` for official OpenAI Sign in with ChatGPT OAuth 2.0 + PKCE + Direct Responses API
- **`TDR-AGENTS-005` (Approved — Tier 0/1):** `MacOsKeychainVault` via `/usr/bin/security -i` stdin pipe (zero extra crates)
- **Still Gated:** Tier 2/3 OS worker isolation, typed file tools (`TOOL-01`), and any additional external crates require isolated experiments and Owner approval under ADR-015.

## Verification Commands (Offline)

Run from `source/runtime/`:

```bash
export PATH="$HOME/.cargo/bin:$PATH"
export CARGO_TARGET_DIR="../../local/cargo-target"

cargo fmt --check
cargo check --workspace --offline
cargo clippy --workspace --all-targets --offline -- -D warnings
cargo test --workspace --offline
cargo run -q -p harness-runtime --offline -- --self-check
```
