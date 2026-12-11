# GADHD architecture

GADHD uses a pure functional core (`AutodoStateMachine`, `AssignedItemFilters`, `QueuePresentation`), a serialized SQLite3 graph store (`SQLiteGraphStore`), and CLI authentication providers.
The native macOS 26 shell uses AppKit windows and SwiftUI content.

## Modules (in Axiomatic DP sequence)

1. **Auth & Transport (`DP10`)**: `ProcessRunner` (concurrent pipe draining, 20s-25s timeout, cancellation), `HTTPTransport` (case-insensitive headers, `noRedirect()`, BOM stripping), `GitHubCLIAccount`, `AccountSession` (pre-save identity check), `AzureCLIAccount` (epoch-safe token cache, flexible `expires_on`, `~/.gitconfig` tenant discovery), `AzureDevOpsSession` (same-tenant retry, token-keyed identity refresh).
2. **Serialized Local Graph (`DP9`)**: `SQLiteGraphStore` (`libsqlite3`, WAL, schema `user_version` 4, `STRICT` tables `nodes`, `edges`, `events`, `workspace_bindings`, explicit `ended_at` index for daily work rollups, partial `defer_until` index, `deleted_at` soft delete with exact line images for undo and redo, `WITH RECURSIVE` parent traversal, WAL-safe `VACUUM INTO` backup, `clearAll()`, per-org delete).
3. **Pure Local View Filtering (`DP1`)**: `AssignedItemFilters` + `ActiveFilterDimension.applyingClear(to:)` (no reverse coupling to `GADHDAppModel`). Local search accepts quoted phrases, exclusions, and exact metadata qualifiers. A source qualifier can name an adapter's `sourceID`.
4. **Per-Provider Status & Errors (`DP6`)**: `GADHDAppModel` keeps separate errors for providers, adapters, storage, and local actions. `githubLastSyncAt`, `adoOrgLastSyncAt`, and `adapterLastSyncAt` record successful source reads.
5. **Remote Sync (`DP2`, `DP3`, `DP5`)**: `GitHubClient` follows separate discovery cursors for assigned, authored, and review-requested work. It merges participation roles and marks capped or broken reads incomplete. It rotates at most 60 hydration attempts per refresh, even when some attempts fail. A partial comment history does not advance `hydratedRemoteUpdatedAt`. The client retains its existing handling for partial errors and rate limits.

   `AzureDevOpsClient` keeps its existing discovery, authentication, and comment paths. Full pages, capped team queries, and skipped team queries keep its snapshot incomplete. Source baselines keep historical activity quiet. `baselineActivityCutoffAt` permits attention for comments after import, including delayed hydration.
6. **Autodo FSM & Single-Owner Pins (`DP4`, `DP7`)**: `AutodoStateMachine` owns `lane(for:isPinned:)`, fresh work-session lines on `ACT`, multi-edge `supersededEdges`, and pure transitions. `AppManifest.pinnedItemIDs` is the sole pin owner, pruned on close/finish; Focus-only mode has a persistent escape bar.
7. **Explicit Presentation (`DP8`)**: `GADHDAppModel` owns `QueuePresentation`, `initialLoadTask` barrier, FIFO `writeChain` with `flushPendingWrites()`, `refreshGeneration`, and post-await generation guards. `MenuBarView` and `SettingsView` read the current queue presentation directly. Each completed source updates presentation without waiting for slower sources.

   `MenuBarWindowController` owns the status item, presentation mode, and one retained window.
   Both modes reuse one hosting controller, so drafts and filters survive mode changes.
   Native window closure returns to popover mode.
   Menu-bar clicks restore and focus an existing native window.

8. **Serialized Mutations (`DP9`, `DP16`)**: `mutationGate` runs sync reconciliation, API ingestion, and reset one at a time. Sync and API ingestion drain `writeChain`, read stored event IDs, and save outputs before they change memory. A concurrent local command keeps its work sessions. The merge also keeps new remote metadata and attention in memory and on disk. A remote closure still ends the task through the state machine. A newer refresh does not discard an activity that the store already saved.

   API ingestion throws on a failed save, so the API returns `500` and memory stays unchanged. Reset backs up `graph.sqlite` with `VACUUM INTO` and stops without a wipe when backup fails. Undo stores exact task, line, search, and soft-delete images. It keeps newer remote activity unless the command itself cleared attention.
9. **Adapter Runtime (`DP11`)**: The app accepts `sourceAdapters` at initialization and polls them beside the built-in sources. Each adapter owns its source ID, baseline scope, errors, and freshness. A source ID must be unique and must not contain `::`. The app rejects a batch that changes another source's tasks. Only complete open snapshots remove missing items from that source.

   Initial imports store `baselineActivityCutoffAt` in each task payload, without a schema migration. Late comments after that cutoff still raise attention. Built-in GitHub and ADO sign-in paths stay specialized. Push integrations continue through the local API; the runtime does not subscribe to `signalStream()`.
