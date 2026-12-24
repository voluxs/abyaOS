# abya (`abyaAgent`) — Source Repository

**Status:** Active Development (`SLICE-04` merged on `main`) · **Product Name:** `abya` (lowercase) · **Technical Convention:** `abyaAgent`

Native-first personal AI agent harness consisting of an independent Rust background runtime (`runtime/`) and native Apple SwiftUI clients (`clients/apple/`). Private institutional knowledge (`../knowledge/`) and local experiments/evidence/builds (`../local/`) live physically outside this repository (ADR-011/012).

## Repository Layout

- `runtime/` — Platform-independent Rust workspace:
  - `crates/harness-domain`: `std`-only persistent agent domain, state machine, graph validation, and default-deny capability policy (zero external dependencies).
  - `crates/harness-runtime`: Bounded Tokio supervisor, authenticated 34-route loopback HTTP/JSON + SSE daemon (`axum`), permanent SQLite WAL+FTS5 store (`rusqlite`), macOS Keychain credential vault, deterministic simulated provider, and OpenAI Sign in with ChatGPT OAuth 2.0 + PKCE Direct Responses adapter (`reqwest`).
- `clients/apple/` — Native Swift 6 / SwiftUI package (`HarnessContracts`, `HarnessClient`, `HarnessMacUI`, `HarnessMacApp`) with zero external SwiftPM dependencies.
- `contracts/agents/v1/` — Active local HTTP/JSON + SSE wire contract documentation and schema (`TDR-AGENTS-004`).
- `packages/` — Reserved for future shared native design packages (`ABYADesign/`, `ABYAComponents/`, pending ADR-014 / `EXP-007`).
- `scripts/` — Deterministic local verification (`verify.sh`) and ad-hoc signed macOS `.app` bundle builder (`build-macos-app.sh`).

## Prerequisites

- **Git** (local repository; no remote configured by default)
- **Swift 6.0+ & Xcode** (macOS 15+ target; Xcode required for `.app` bundles, SwiftUI UI tests, and future iOS targets)
- **Rust (`rustup` / `rustc` / `cargo`)**

## Local Verification & Build

```bash
./scripts/verify.sh
./scripts/build-macos-app.sh --release
```
