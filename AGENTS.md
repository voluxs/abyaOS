# Engineering Rules — Source Repository

This file contains sanitized engineering rules for the `source/` repository. Authoritative private documentation lives outside this repository in the separate local `knowledge/` repository (ADR-011/012).

## Architecture Boundaries

- **Native-first:** Platform-independent Rust runtime (`runtime/`) and native Swift/SwiftUI Apple clients (`clients/apple/`). No web wrapper, no React/TypeScript UI, no embedded browser in MVP.
- **Single operational authority:** The Rust runtime owns authoritative state, permissions, scheduling, and accounting. Native clients maintain derived state only.
- **Zero idle inference:** Creating, editing, inspecting, or organizing agents/graphs must produce zero inference requests.
- **Default-deny security:** Enforce permissions in deterministic code. Never delegate security enforcement to model prompts. Never execute arbitrary shell or generated code without independently verified isolation.
- **No secrets or live credentials:** Never commit API keys, OAuth tokens, private keys, or personal data to this repository. Never enable automatic paid provider fallback.

## Dependency & Verification Discipline

- **Evidence-based dependencies (ADR-015):** Do not silently adopt external crates or Swift packages before their corresponding isolated experiment and independent review pass.
- **Isolated branches/worktrees:** Implement changes on task branches/worktrees, never unreviewed edits directly to `main`.
- **Honest evidence:** Record exact commands, versions, exit codes, and outcomes (`passed`, `failed`, `blocked`, `inconclusive`, `not_run`). Never fabricate test results or claim checks passed on unavailable toolchains.
- **Token-efficient verification (default):** During routine fixes and iteration, run only targeted quiet checks for the modified language/module (e.g. `cargo test -q <module>` or `swift test --filter <suite>`). Reserve the full `scripts/verify.sh` suite and full release app bundles for major changes, merges, releases, or explicit user requests.
- **Independent review:** All non-trivial changes require independent quality/security review before merge.
