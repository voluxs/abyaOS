# Agents Wire Contract — v1 (Active Local Slice)

**Status:** `ACTIVE-LOCAL-SLICE (TDR-AGENTS-004 Approved)` · **Contract Version:** `"agents/v1-draft"`

Versioned loopback HTTP/JSON + SSE wire contract between the Rust runtime (`runtime/crates/harness-runtime/src/server.rs`) and native Apple clients (`clients/apple/Shared/HarnessContracts/`). All endpoints require local bearer authentication.

> **Schema Sync Note:** `schema-draft.json` covers core SLICE-03 types; additive SLICE-04/SLICE-05 wire types (`OAuthStartResponse`, `BackupReport`, `WorkspaceRecord`, extended `ProviderDescriptor`) are queued for schema synchronization.

## Active HTTP/JSON + SSE Route Index (34 Routes on `main`)

| Domain | Method(s) | Route |
|---|---|---|
| **Runtime** | `GET` | `/v1/health`, `/v1/diagnostics` |
| **Runtime** | `POST` | `/v1/runtime/shutdown`, `/v1/runtime/backup` |
| **Agents** | `GET`, `POST` | `/v1/agents` |
| **Agents** | `GET`, `PATCH`, `DELETE` | `/v1/agents/{id}` |
| **Agents** | `GET` / `POST` | `/v1/agents/{id}/revisions`, `/v1/agents/{id}/archive`, `/v1/agents/{id}/restore` |
| **Graph** | `GET`, `POST`, `PATCH`, `DELETE` | `/v1/graph/edges` |
| **Graph** | `GET`, `PUT` | `/v1/graph/layout` |
| **Knowledge** | `GET`, `POST` | `/v1/knowledge` |
| **Knowledge** | `GET`, `DELETE` | `/v1/knowledge/{id}` |
| **Inference** | `GET` | `/v1/inference/providers`, `/v1/inference/models` |
| **Inference** | `POST` | `/v1/inference/providers/openai_siwc/oauth/start`, `/v1/inference/providers/openai_siwc/refresh-models`, `/v1/inference/providers/{id}/revoke`, `/v1/inference/provider-state` |
| **Conversations** | `GET`, `POST` | `/v1/conversations` |
| **Conversations** | `GET`, `PATCH`, `DELETE` | `/v1/conversations/{id}` |
| **Conversations** | `POST` | `/v1/conversations/{id}/archive`, `/v1/conversations/{id}/restore`, `/v1/conversations/{id}/messages` |
| **Executions** | `GET`, `POST` | `/v1/executions` |
| **Executions** | `GET` / `POST` | `/v1/executions/{id}`, `/v1/executions/{id}/cancel` |
| **Approvals** | `GET`, `POST` | `/v1/approvals`, `/v1/approvals/{id}/decide` |
| **Observability** | `GET` | `/v1/usage`, `/v1/audit` |
| **Emergency** | `POST` | `/v1/emergency-stop`, `/v1/emergency-stop/reset` |
| **Events (SSE)** | `GET` | `/v1/events` |

### IOS-01C owner memory

POST /v1/memories requires use_as_memory=true. Older daemons reject this path before writing any note. Ordinary knowledge defaults to false. True requires an owner-created new document for an existing agent or workspace, title up to 128 UTF-8 bytes and nonblank content up to 1024 bytes. No global scope, agent observations, acting agent or update by ID. Forget via DELETE. Only authorized knowledge.read matches qualify. At most four memories and other matches combined enter a turn, with saved memories preferred. Memory content may reach the selected provider as reference data on explicit inference. Existing ordinary notes keep title-only retrieval. knowledge_updated carries id and revision, knowledge_deleted carries id. Re-query after changes. This does not grant mobile network access.

### Companion snapshot

The authenticated Mac client posts a CompanionSelection to `/v1/companion/snapshot` on loopback. Rust rechecks active status, creation timestamp, agent revision, workspace, message ownership, emergency stop and memory permissions under one lock. It returns a no-store CompanionSnapshot limited to 1 MiB, the last 100 messages and up to 40 owner-enabled memories, or denies unavailable selections with 403. Memories can include facts from other conversations. Only the response projection crosses the approved TLS session. Each manual refresh repeats authorization. Previously displayed content cannot be recalled.
