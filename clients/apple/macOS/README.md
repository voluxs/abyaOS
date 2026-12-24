# macOS Native Client Target — abya (`abyaAgent`)

- **Status:** Active native SwiftUI macOS client (`HarnessMacUI` + `HarnessMacApp`) built with zero external SwiftPM dependencies and packaged into an ad-hoc locally signed `.app` bundle with embedded `harness-runtime`.
- **Architecture:** Native SwiftUI-first macOS desktop experience (ADR-001, ADR-008, TDR-AGENTS-006 Option C) consuming `HarnessContracts` and `HarnessClient`. Authoritative state and security enforcement remain in the Rust runtime; the macOS client maintains derived UI state only.
- **Modes (provisional working names per `DESIGN.md`):**
  - **Command:** Multi-turn conversations, direct tasks, live streaming, approval inbox, notifications.
  - **Studio:** Interactive organization graph, Agents, Workspaces, Knowledge, contextual Inspector, provider/model configuration.
  - **System:** Usage/quota, Audit & Activity diagnostics, Security/Keychain & SQLite backup controls, Settings.
- **Design constraints (ADR-014, ADR-015, ADR-016):** Product name is **`abya`** (lowercase); technical convention is **`abyaAgent`**. Zero third-party Swift packages without approved experiments; visual identity (colors, typography, iconography, Figma layouts) remains Owner-controlled.

## Build & Launch `.app` Bundle

Run from `source/` (outputs strictly outside `source/` at `../local/dist/AgentHarness.app`):

```zsh
./scripts/build-macos-app.sh --release && open ../local/dist/AgentHarness.app
```

Pass `--debug` for a debug build, or `SWIFTPM_EXTRA_FLAGS="--disable-sandbox"` when running inside a nested sandbox.
