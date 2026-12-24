# Changelog

All notable changes to the `abya` (`abyaAgent`) source repository are documented in this file.

## [Unreleased]

### Added
- `SLICE-05` + `E01`–`E07` + Live OpenAI Sign in with ChatGPT fixes (unified on `main`): Application lifecycle coordinator, first-launch onboarding, non-destructive workspace discovery, OAuth cancellation/reconnection, chunked macOS Keychain vault, lowest-model testing cap, E03 memory isolation, E05 delegation dispatch re-check, and E06 isolated backup/restore.
- `IOS-01C`: Share a read-only conversation and scoped memories over a short-lived private Wi-Fi session, add an isolated offline Mac preview for device trials, and validate conversation snapshots against selected workspace, agent, and thread.
- `IOS-01B`: Simulated native Command, Activity, and Agents updates with route-scoped drafts, request reconciliation, resumable events, approval safeguards, and Swift regression tests.
- `IOS-01A`: Native iOS companion foundation (`abya` / `abyaAgent`) — isolated macOS-only `LocalDaemonLauncher` with `#if os(macOS)`, added `.iOS(.v18)` support and `HarnessIOSCore` to `clients/apple/Package.swift`, implemented native SwiftUI Command/Studio/System iOS app (`clients/apple/iOS/HarnessIOSApp/`), reproducible Personal-Team Xcode project (`abyaAgentIOS.xcodeproj`) with Debug/Release `.xcconfig` files, deterministic simulated streaming/cancellation/lifecycle tests (`HarnessIOSCoreTests`, `abyaAgentIOSTests`), and physical-device installation & 7-day renewal guide (`clients/apple/iOS/README.md`).

## [0.4.0-slice04] - 2026-12-23
### Added
- Permanent SQLite WAL + FTS5 (`unicode61 remove_diacritics 2`) persistence (`sqlite_store.rs`) via owner-approved `rusqlite =0.32.1` (`bundled`, `backup`), zero-loss `store.json` migration, and online `PRAGMA integrity_check` backup (`POST /v1/runtime/backup`).
- macOS Keychain credential vault (`vault.rs`, `MacOsKeychainVault` via `/usr/bin/security -i` stdin pipe; zero secrets in `argv`, SQLite, JSON, or logs).
- Official OpenAI Sign in with ChatGPT OAuth 2.0 + PKCE `S256` + Direct Responses API (`openai_siwc.rs`, `store: false`, `stream: true`) via owner-approved `reqwest =0.12.28` (`rustls-tls`), with zero automatic paid API-key fallback and zero idle inference.
- Native macOS `SettingsView` OAuth sign-in, model refresh, credential revocation, and verified SQLite backup controls; `AgentInspectorView` provider/model pickers; `CommandView` Live OpenAI vs Simulated indicators.

## [0.3.0-slice03] - 2026-12-23
### Added
- Persistent multi-turn conversations (`GET/POST /v1/conversations`, `GET/PATCH/DELETE /v1/conversations/{id}`, `POST /archive`, `POST /restore`, `POST /v1/conversations/{id}/messages`) with bounded selective history assembly (`select_bounded_history`) and schema v3 persistence.
- Extended `ProviderRegistry`, `CredentialVault` (`NullGatedVault`), and prepared (disabled) `OpenAISiwcPreparedProvider` (`GET /v1/inference/providers`, `POST /v1/inference/providers/{id}/revoke`) with zero silent fallback.
- Strengthened M2 security boundaries: `evaluate_knowledge_write` (blocking acting-agent `owner` authority forgery and cross-scope writes/deletes), delimiter-hardened `redact_sensitive`, and negative tests for `413`, approval expiry/binding/revision mismatch, and disabled providers.
- Extended native macOS `CommandView` with persistent conversation navigation, retry on failed turns, and scroll-up lock (`Jump to Latest`), fixed `AgentInspectorView` unsaved-edit preservation across remote updates, and added `SettingsView` provider management and runtime diagnostics.

## [0.2.1-slice02] - 2026-12-23
### Changed
- Converted macOS `CommandView` to full-height conversational layout, made `AgentInspectorView` contextual across views, and fixed `StudioGraphView` canvas zoom/drag math and bidirectional edge attachment.

## [0.2.0-m2] - 2026-12-23
### Added
- Integrated `RuntimeSupervisor` into the loopback HTTP/JSON + SSE daemon with bounded concurrency, bounded task queues, per-task timeouts, panic isolation, permit-releasing delegation, startup crash reconciliation, and graceful shutdown (`POST /v1/runtime/shutdown`).
- Added provider-independent `InferenceProvider` abstraction, deterministic `SimulatedInferenceProvider`, and hierarchical atomic `QuotaLedger` with explicit `simulated`/`estimated`/`reported`/`unavailable` usage classification.
- Expanded persistent agent lifecycle with descriptions, structured inference policies, configuration revision history, archival, restoration, retention-safe tombstone deletion, `agents/<id>/SOUL.md` mirroring, and persistent Studio graph layout (`GET/PUT /v1/graph/layout`).
- Hardened interim atomic JSON + Markdown persistence (`fsync`, `.bak` recovery, corruption quarantine, `daemon.json` `0600`, secret redaction) and security boundaries (persistent emergency-stop latch, server-side knowledge scope checks, approval binding/expiry/revision verification).
- Unified Swift `HarnessContracts` and `HTTPRuntimeClient` 1-to-1 with the Rust daemon, decoupled background daemon lifecycle from the macOS app window (`RT-01`), and connected all 9 macOS SwiftUI surfaces to authoritative runtime state.

## [0.1.1-slice01] - 2026-12-23
### Added
- Implemented initial authenticated local loopback Rust daemon and atomic persistence (`SLICE-01-rust`).
- Added live `HTTPRuntimeClient`, `LocalDaemonLauncher`, Apple-HIG macOS UI, and embedded `harness-runtime` helper inside `.app` bundle (`SLICE-01-apple`).

## [0.1.0-m1] - 2026-12-23
### Added
- Adopted owner-approved `tokio =1.55.0` (`TDR-AGENTS-002`) with bounded `RuntimeSupervisor` (`CORE-01`), native SwiftUI macOS shell (`APP-01`), SSE frame parser (`APP-02-prep`), and ad-hoc signed `.app` bundle script (`APP-02-bundle`).

## [0.0.1-m0] - 2026-12-23
### Added
- Initialized sanitized `source/` repository layout (`runtime/`, `clients/apple/`, `contracts/agents/v1/`, `packages/`, `scripts/`) physically separated from private `knowledge/` and `local/` directories (`INIT-01`/`INIT-02`).
- Added deterministic local verification script `scripts/verify.sh`.
