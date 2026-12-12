# GADHD requirements

## Requirements (confirmed by abossard)

| FR | Statement | Range | From | Basis |
|---|---|---|---|---|
| FR1 | Filter visible work locally | Source, kind, role, state, org, repo, issue type, and label filters alter only the local view with zero account changes | Configurable filters | stated |
| FR2 | Sync remote work items accurately | Open GitHub issues/PRs and ADO authored/reviewer PRs sync reliably; closures apply only on complete open snapshots | Multi-source work stream | stated |
| FR3 | Hydrate comments within rate limits | Open items with unseen updates hydrate comments and review deep links without starvation past caps or bot blindness | Direct comment links | stated |
| FR4 | Track work sessions and parent context | Autodo start/pause/finish sessions record chronological durations, daily rollups, and visible issue parent titles | Autodo + parent context | stated |
| FR5 | Separate baseline seeding from incoming surges | Initial seeding per source scope stays calm; unseen human comments surge once with idempotent deduplication | Incoming comment surges | stated |
| FR6 | Isolate freshness and error domains | Each provider, ADO org, storage layer, and UI action tracks freshness and errors independently | Calm diagnostics | inferred |
| FR7 | Maintain Right Now pins and escapable Focus mode | One pin owner caps focus at 3 items, prunes closed items, and keeps Focus-only mode always escapable | Focus ergonomics | stated |
| FR8 | Keep background sync calm while local edits respond immediately | Local FSM edits and new surges update the view immediately; non-surge background changes stage quietly | ADHD visual ergonomics | stated |
| FR9 | Persist state atomically with generation safety | Serialized FIFO SQLite writes, post-await generation guards, and full reset across manifest and graph store | Local graph store | stated |
| FR10 | Isolate GitHub CLI and per-org ADO authentication | Pre-save GitHub identity checks, deadlock-free CLI execution, epoch-safe token caches, and independent per-org ADO sync | GitHub CLI + ADO auth | stated |
| FR11 | Ingest diverse work sources through one contract | Current and future adapters emit four normalized `SourceSignal` cases without changes to the engine, the store, or the action buttons | Pluggable source adapters | stated |
| FR12 | Defer items with stable schedules and instant wake-up | One bounded random `deferUntil` persists in SQLite without re-rolling; any remote human activity or status change clears `deferUntil` and wakes immediately | Deterministic DEFER | stated |
| FR13 | Hide unwanted items silently with reversible restore | `FORGET` silences all remote comments, status changes, and reopens until explicit `UNFORGET` from the Forgotten archive | Reversible FORGET | stated |
| FR14 | Launch confirmed work context on ACT | `WorkspaceBinding` opens the webpage, VS Code folder, and optional terminal only after user confirmation with zero silent guessing or window hijacking | ACT workspace context | stated |
| FR15 | Record every user interaction as equal progress | `ACT`, `UN-ACT`, `DEFER`, `FORGET`, and `DONE` log touches in SQLite with equal visual dignity and zero overdue or guilt metrics | ADHD interaction dignity | stated |
| FR16 | Undo and redo up to 100 user actions with history navigation | Bounded 100-step delta stack reverses and replays every user action (1-step or jump) without triggering external launches | 100-step undo history | stated |
| FR17 | Let any agent use the app with one user step | The user copies one connection; the agent lists its operations and completes a task with no extra instructions | Agent access | stated |
| FR18 | Attach agent work to the right item | One record names one item and one agent, and holds a bundle of session id, folder, tags, token use, and free fields; a record never starts an active interval | Agent metadata | stated |
| FR19 | Show how often each item was touched | Buttons show ACT, DEFER, and AGENT counts; counts of hidden members add to their lead; user and agent counts stay separate | Counts on buttons | stated |
| FR20 | Combine items without losing their identity | A merge hides the lower item in a lead; the lead can change; release restores the exact earlier state and separates the items again; no item is deleted; no cycle forms | Eternal items | stated |
| FR21 | Limit agent actions to what the user granted | Each agent has its own revocable grant; a call outside the grant fails; every agent action is logged and can be undone | Agent control | stated |

## Constraints

See [_shared/constraints.md](constraints.md).

## Design

### Level 1 (Decoupled)

| FR | DP10 PerOrgAuthClient | DP9 SerializedSQLiteStore | DP1 ViewFilter | DP11 WorkSourceAdapter | DP6 PerProviderSyncStatus | DP2 RemoteSyncScope | DP4 WorkSessionLedger | DP7 SingleOwnerPinsAndFocus | DP14 WorkspaceBinding | DP3 HydrationWatermark | DP5 PerSourceBaseline | DP12 DeferSchedule | DP13 ForgottenArchive | DP15 InteractionLedger | DP16 CommandUndoHistory | DP8 ExplicitPresentationIntent |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| FR10 | X | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| FR9 | 0 | X | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| FR1 | 0 | 0 | X | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| FR11 | 0 | 0 | 0 | X | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| FR6 | X | 0 | 0 | 0 | X | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| FR2 | X | X | 0 | X | 0 | X | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| FR4 | 0 | X | 0 | 0 | 0 | 0 | X | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| FR7 | 0 | X | 0 | 0 | 0 | 0 | 0 | X | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| FR14 | 0 | X | 0 | X | 0 | 0 | 0 | 0 | X | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| FR3 | X | X | 0 | 0 | 0 | X | 0 | 0 | 0 | X | 0 | 0 | 0 | 0 | 0 | 0 |
| FR5 | 0 | X | 0 | 0 | 0 | X | 0 | 0 | 0 | 0 | X | 0 | 0 | 0 | 0 | 0 |
| FR12 | 0 | X | 0 | X | 0 | 0 | X | 0 | 0 | 0 | 0 | X | 0 | 0 | 0 | 0 |
| FR13 | 0 | X | 0 | 0 | 0 | 0 | X | X | 0 | 0 | 0 | 0 | X | 0 | 0 | 0 |
| FR15 | 0 | X | 0 | 0 | 0 | 0 | X | 0 | 0 | 0 | 0 | X | X | X | 0 | 0 |
| FR16 | 0 | X | X | 0 | 0 | 0 | X | X | X | 0 | 0 | X | X | 0 | X | 0 |
| FR8 | 0 | 0 | X | 0 | 0 | 0 | X | X | 0 | 0 | X | X | X | X | X | X |

#### Build and change sequence

1. `DP10 PerOrgAuthClient`, `DP9 SerializedSQLiteStore`, `DP1 ViewFilter`, `DP11 WorkSourceAdapter`
2. `DP6 PerProviderSyncStatus`, `DP2 RemoteSyncScope`, `DP4 WorkSessionLedger`, `DP7 SingleOwnerPinsAndFocus`, `DP14 WorkspaceBinding`
3. `DP3 HydrationWatermark`, `DP5 PerSourceBaseline`, `DP12 DeferSchedule`, `DP13 ForgottenArchive`
4. `DP15 InteractionLedger`, `DP16 CommandUndoHistory`
5. `DP8 ExplicitPresentationIntent`

#### Off-diagonal reasons

- FR6 / DP10: Auth and network status come from each CLI and org client.
- FR2 / DP10, DP9, DP11: Remote sync reads through authenticated clients, normalizes output through `WorkSourceAdapter`, and commits into SQLite.
- FR4 / DP9: `graph.sqlite` stores work sessions, implicit `UN-ACT` reentry lines, and parent references.
- FR7 / DP9: Closing a task in reconciliation prunes its ID from `pinnedItemIDs`.
- FR14 / DP9, DP11: Confirmed `WorkspaceBinding` records persist in `graph.sqlite` and resolve canonical item or repository URLs emitted by `WorkSourceAdapter`.
- FR3 / DP10, DP9, DP2: Comment hydration reads changed open items through authenticated clients and stores `hydratedRemoteUpdatedAt`.
- FR5 / DP9, DP2: Baseline vs surge seeding uses deduplicated external event IDs from SQLite over open sync snapshots.
- FR12 / DP9, DP11, DP4: `DeferSchedule` persists `deferUntil` in `graph.sqlite`, wakes on `WorkSourceAdapter` human or status signals, and seals an active session when deferring from `Acting`.
- FR13 / DP9, DP4, DP7: `ForgottenArchive` persists `Forgotten` state in `graph.sqlite`, seals any active session on `FORGET`, and removes hidden IDs from `pinnedItemIDs`.
- FR15 / DP9, DP4, DP12, DP13: `InteractionLedger` records every user touch emitted by `WorkSessionLedger`, `DeferSchedule`, and `ForgottenArchive` in `graph.sqlite`.
- FR8 / DP1, DP4, DP7, DP5, DP12, DP13, DP15: Presentation orders filtered items via `AutodoStateMachine.lane(for:isPinned:)` and hides `Deferred` and `Forgotten` items. It also displays calm daily progress from `InteractionLedger`.

### Level 1b (Agents and merge, decoupled)

The matrix keeps the Level 1 design parameters as fixed owners.
It adds five design parameters for FR17 to FR21.

| FR | DP20 MergeForest | DP21 AgentScopes | DP17 AgentGateway | DP18 ItemMetadataLedger | DP19 ActionCounts |
|---|---|---|---|---|---|
| FR20 | X | 0 | 0 | 0 | 0 |
| FR21 | 0 | X | 0 | 0 | 0 |
| FR17 | 0 | X | X | 0 | 0 |
| FR18 | 0 | 0 | X | X | 0 |
| FR19 | X | 0 | 0 | X | X |

#### Build and change sequence (Level 1b)

1. `DP20 MergeForest`, `DP21 AgentScopes`
2. `DP17 AgentGateway`
3. `DP18 ItemMetadataLedger`
4. `DP19 ActionCounts`

#### Off-diagonal reasons (Level 1b)

- FR17 / DP21: The connection that the user copies holds a token that `AgentScopes` issues.
- FR18 / DP17: An agent record arrives through `AgentGateway`.
- FR19 / DP20, DP18: A lead adds the counts of its members. `ItemMetadataLedger` holds the events that the counts read.
- FR20, FR21 / DP9, DP16: Merge edges, agent events, and grants persist in the serialized store, and every merge and agent action is one undo step.
- FR18, FR19 / DP15: User touches stay in `InteractionLedger`. An event with an agent id never counts as a user touch.
- FR8 / DP20: Presentation hides a merged member and shows it inside its lead.
