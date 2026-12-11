# Autodo interaction specification

This document specifies the next Autodo interaction model and the pluggable adapter contract for GADHD.
It builds on the current Swift 6 engine in `AutodoStateMachine.swift`, `SQLiteGraphStore.swift`, `DomainModels.swift`, and `MenuBarView.swift`.
GADHD is a tool for organizing work.
It does not diagnose, treat, or improve ADHD.

## 1. Interaction model and states

The next Autodo engine uses five lifecycle states for every `WorkTask`.
At most one `WorkTask` stays in `Acting` at any time.

| State | Meaning | Visible lane |
|---|---|---|
| `Idle` | Open work that waits for a choice from the user. | `surged` when `attention` is present, `focus` when pinned, else `stream` |
| `Acting` | The single active task that the user works on now. | `acting` (top hero card) |
| `Deferred` | Open work that rests until `deferUntil` expires or a remote change arrives. | `deferred` (hidden from main stream until wake-up or filter) |
| `Forgotten` | Hidden work that stays silent until the user restores it. | `forgotten` (visible only in the Forgotten archive) |
| `Done` | Completed, upstream-closed, or out-of-scope work. | `done` (hidden when state filter is `Open`) |

### Exposed 1-to-3 actions per item

Each item exposes at most three actions so the user scans one clear choice at a time.

- **On non-active items (`Idle` and viewed `Deferred`):** `ACT`, `DEFER`, and `FORGET`.
- **On the single `Acting` item:** implicit `UN-ACT` (triggered when the user selects `ACT` on another item), explicit `DEFER`, and explicit `DONE`.
- **In the Forgotten archive (`Forgotten`):** `UNFORGET`.
- **In the Closed view (`Done`):** `REOPEN` and `FORGET`.

The single-active invariant removes the need for a separate Pause button on the `Acting` card.
When the user selects `ACT` on a second item, the engine runs `UN-ACT` on the current `Acting` item in the same atomic transaction.

## 2. Exhaustive state transition table

The pure engine evaluates `AutodoStateMachine.transition(_:on:)` for every `(State, Event)` pair.
Every event below has one defined outcome.
No-op cells return `.success` with the unchanged task and zero new rows.
Illegal cells return `.failure(.illegalTransition(from:event:))`.

### Transitions from `Idle`

| Event | Next state | Data and side effects |
|---|---|---|
| `ACT` | `Acting` | Runs implicit `UN-ACT` on any other `Acting` item. Seals prior `currentLine`, creates active `AutodoLine` at `now`, clears `attention` and `deferUntil`, sets `rankTimestamp = now`, logs `act` touch, and opens `WorkspaceBinding`. |
| `UN-ACT` | `Idle` | No-op. Item is not `Acting`. |
| `DEFER` | `Deferred` | Stores one bounded random `deferUntil` computed by the caller, clears `attention`, keeps `currentLine` open, removes item from main stream, and logs `defer` touch. |
| `FORGET` | `Forgotten` | Seals `currentLine` with no duration, sets `currentLine = nil`, clears `attention` and `deferUntil`, removes ID from `pinnedItemIDs`, and logs `forget` touch. |
| `UNFORGET` | `Idle` | No-op. Item is not `Forgotten`. |
| `DONE` | `Done` | Seals `currentLine`, sets `currentLine = nil`, clears `attention` and `deferUntil`, removes ID from `pinnedItemIDs`, sets `remoteState = .closed` for `.local` items, and logs `done` touch. |
| `REOPEN` | `Idle` | No-op. Item is already open. |
| `RemoteHumanActivity` | `Idle` | Updates `latestActivity` and logs deduplicated event. If `actorKind == .human` and `remoteState == .open`, creates `.externalSurge` line, sets `attention`, and raises `rankTimestamp` to move item into `surged`. Viewer activity clears older `attention`. |
| `RemoteStatusChange` | `Idle` | Updates metadata (`roles`, `reviewStatus`, `labels`, `parent`, `remoteUpdatedAt`). Sets `attention` and moves item into `surged` when a human assigns the user or requests a review. |
| `RemoteClosed` | `Done` | Seals `currentLine`, sets `remoteState` to `.closed` or `.merged`, sets `currentLine = nil`, clears `attention`, removes ID from `pinnedItemIDs`, and logs `remote_closed`. |
| `RemoteOutOfScope` | `Done` | Seals `currentLine`, sets `currentLine = nil`, clears `attention` and `deferUntil`, removes ID from `pinnedItemIDs`, keeps `remoteState` as it is, and logs `remote_out_of_scope`. |
| `DeferTimerExpired` | `Idle` | No-op. `deferUntil` is `nil`. |

### Transitions from `Acting`

| Event | Next state | Data and side effects |
|---|---|---|
| `ACT` | `Acting` | Idempotent focus. Keeps active `AutodoLine` running without resetting `startAt`, re-focuses `WorkspaceBinding`, and logs no duplicate session. |
| `UN-ACT` | `Idle` | Triggered implicitly when user runs `ACT` on another item. Seals active `AutodoLine` with elapsed duration, updates `totalWorkSeconds` and `sessionCount`, creates `.workReentry` line at `now`, sets `rankTimestamp = now` at top of `stream`, and logs `un_act` touch. |
| `DEFER` | `Deferred` | Seals active `AutodoLine` with elapsed duration, updates `totalWorkSeconds` and `sessionCount`, creates parked `.workReentry` line, stores one bounded `deferUntil`, clears `attention`, and logs `defer` touch. |
| `FORGET` | `Forgotten` | Seals active `AutodoLine` with elapsed duration, updates `totalWorkSeconds` and `sessionCount`, sets `currentLine = nil`, clears `attention` and `deferUntil`, removes ID from `pinnedItemIDs`, and logs `forget` touch. |
| `UNFORGET` | `Acting` | No-op. Item is not `Forgotten`. |
| `DONE` | `Done` | Seals active `AutodoLine` with elapsed duration, updates `totalWorkSeconds` and `sessionCount`, sets `currentLine = nil`, clears `attention` and `deferUntil`, removes ID from `pinnedItemIDs`, sets `remoteState = .closed` for `.local` items, and logs `done` touch. |
| `REOPEN` | `Acting` | No-op. Item is already active. |
| `RemoteHumanActivity` | `Acting` | Updates `latestActivity` and logs deduplicated event. If `actorKind == .human`, attaches inline `attention` on the hero card without sealing the running `AutodoLine`. |
| `RemoteStatusChange` | `Acting` | Updates metadata in place without stopping the active `AutodoLine`. |
| `RemoteClosed` | `Done` | Seals active `AutodoLine` with elapsed duration, updates `totalWorkSeconds` and `sessionCount`, sets `remoteState` to `.closed` or `.merged`, sets `currentLine = nil`, clears `attention`, removes ID from `pinnedItemIDs`, and logs `remote_closed`. |
| `RemoteOutOfScope` | `Done` | Seals active `AutodoLine` with elapsed duration, updates `totalWorkSeconds` and `sessionCount`, sets `currentLine = nil`, clears `attention`, removes ID from `pinnedItemIDs`, keeps `remoteState` as it is, and logs `remote_out_of_scope`. |
| `DeferTimerExpired` | `Acting` | No-op. `deferUntil` is `nil`. |

### Transitions from `Deferred`

| Event | Next state | Data and side effects |
|---|---|---|
| `ACT` | `Acting` | Runs implicit `UN-ACT` on any other `Acting` item. Clears `deferUntil` and `attention`, seals the prior line, and creates an active `AutodoLine` at `now`. Sets `rankTimestamp = now`, logs an `act` touch, and opens `WorkspaceBinding`. |
| `UN-ACT` | `Deferred` | No-op. Item is not `Acting`. |
| `DEFER` | `Deferred` | No-op. Preserves existing `deferUntil` so repeated actions or sync refreshes never re-roll the schedule. |
| `FORGET` | `Forgotten` | Seals `currentLine`, sets `currentLine = nil`, clears `deferUntil` and `attention`, removes ID from `pinnedItemIDs`, and logs `forget` touch. |
| `UNFORGET` | `Deferred` | No-op. Item is not `Forgotten`. |
| `DONE` | `Done` | Seals `currentLine`, sets `currentLine = nil`, clears `deferUntil` and `attention`, removes ID from `pinnedItemIDs`, sets `remoteState = .closed` for `.local` items, and logs `done` touch. |
| `REOPEN` | `Deferred` | Illegal transition. Item is already open and deferred. |
| `RemoteHumanActivity` | `Idle` | Updates `latestActivity` and logs deduplicated event. If `actorKind == .human` and `remoteState == .open`, clears `deferUntil`, creates `.externalSurge` line, sets `attention`, sets `rankTimestamp = max(rankTimestamp, occurredAt)`, and wakes item into `surged`. Bot or viewer activity keeps `Deferred`. |
| `RemoteStatusChange` | `Idle` | Clears `deferUntil`, updates metadata, creates `.externalSurge` line, sets `attention`, sets `rankTimestamp = max(rankTimestamp, occurredAt)`, and wakes item into `surged`. |
| `RemoteClosed` | `Done` | Clears `deferUntil`, seals `currentLine`, sets `remoteState` to `.closed` or `.merged`, sets `currentLine = nil`, clears `attention`, removes ID from `pinnedItemIDs`, and logs `remote_closed`. |
| `RemoteOutOfScope` | `Done` | Clears `deferUntil`, seals `currentLine`, sets `currentLine = nil`, clears `attention`, removes ID from `pinnedItemIDs`, keeps `remoteState` as it is, and logs `remote_out_of_scope`. |
| `DeferTimerExpired` | `Idle` | Runs when `now >= deferUntil`. Clears `deferUntil`, creates `.deferExpired` line stamped at `deferUntil`, sets `rankTimestamp = deferUntil` at top of `stream` with `attention = nil`, and logs `defer_expired`. |

### Transitions from `Forgotten`

| Event | Next state | Data and side effects |
|---|---|---|
| `ACT` | `Forgotten` | Illegal transition. User must run `UNFORGET` first. |
| `UN-ACT` | `Forgotten` | No-op. Item is not `Acting`. |
| `DEFER` | `Forgotten` | Illegal transition. User must run `UNFORGET` first. |
| `FORGET` | `Forgotten` | No-op. Item is already hidden. |
| `UNFORGET` | `Idle` | Creates `.reopened` line at `now`, sets `rankTimestamp = now`, clears `deferUntil` and `attention`, restores item to `stream`, sets `remoteState = .open` for `.local` items, and logs `unforget` touch. |
| `DONE` | `Forgotten` | Illegal transition. User must run `UNFORGET` first. |
| `REOPEN` | `Forgotten` | Illegal transition. Use `UNFORGET` to restore a hidden item. |
| `RemoteHumanActivity` | `Forgotten` | Silent update. Updates `latestActivity` and logs deduplicated event for history. Sets no `attention` and creates no line. |
| `RemoteStatusChange` | `Forgotten` | Silent update. Updates stored metadata and `remoteState` (including remote reopen). Keeps `lifecycle = .forgotten` until explicit `UNFORGET`. |
| `RemoteClosed` | `Forgotten` | Silent update. Sets `remoteState` to `.closed` or `.merged` and logs `remote_closed`. Keeps `lifecycle = .forgotten` so the archive stays stable. |
| `RemoteOutOfScope` | `Forgotten` | No-op. The archive stays as it is. |
| `DeferTimerExpired` | `Forgotten` | No-op. `deferUntil` is `nil`. |

### Transitions from `Done`

| Event | Next state | Data and side effects |
|---|---|---|
| `ACT` | `Done` | Illegal transition. User must run `REOPEN` first. |
| `UN-ACT` | `Done` | No-op. Item is not `Acting`. |
| `DEFER` | `Done` | Illegal transition. Completed items cannot be deferred. |
| `FORGET` | `Forgotten` | Moves completed item to `Forgotten`, clears `attention` and `deferUntil`, removes ID from `pinnedItemIDs`, and logs `forget` touch. |
| `UNFORGET` | `Done` | No-op. Item is not `Forgotten`. |
| `DONE` | `Done` | No-op. Item is already `Done`. |
| `REOPEN` | `Idle` | Creates `.reopened` line at `now`, sets `rankTimestamp = now`, sets `remoteState = .open` for `.local` items, and logs `reopen` touch. |
| `RemoteHumanActivity` | `Done` | Silent update. Updates `latestActivity` and logs deduplicated event without reopening the item. |
| `RemoteStatusChange` | `Idle` or `Done` | Updates metadata. If `remoteState` changes from closed or merged to `.open`, transitions to `Idle`, creates `.reopened` line, sets `rankTimestamp = max(rankTimestamp, occurredAt)`, and logs `remote_reopened`. Otherwise stays `Done`. |
| `RemoteClosed` | `Done` | Updates `remoteState` to `.closed` or `.merged` and clears `attention`. |
| `RemoteOutOfScope` | `Done` | No-op. |
| `DeferTimerExpired` | `Done` | No-op. `deferUntil` is `nil`. |

## 3. Deterministic `DEFER` scheduling

The app computes a bounded random delay once when the user triggers `DEFER`.
The default window runs from 18 hours to 48 hours (`64_800` to `172_800` seconds) and stays configurable in `AppPreferences`.
A small shell helper (`DeferDelayProviding`) draws the delay once and passes `deferUntil = now.addingTimeInterval(delay)` into `AutodoStateMachine`.
This separation keeps `AutodoStateMachine` a pure calculation with zero hidden randomness or clock reads.

`SQLiteGraphStore` persists `deferUntil` inside both the JSON payload of `WorkTask` and an indexed `defer_until REAL` column on `nodes`.
Background refreshes, app restarts, filter changes, and repeated `DEFER` events never re-roll `deferUntil`.
Rows keep stable order until `now >= deferUntil` or a remote change arrives.

When human activity or a remote status change arrives for a `Deferred` item, the engine clears `deferUntil`.
It then moves the item into `Idle` inside the `surged` lane.
A pull request that changes its draft flag or the vote of the user counts as a remote status change.
When `now >= deferUntil` with no remote change, the engine clears `deferUntil` and returns the item to `Idle`.
The item appears at the top of `stream` with no red badge or alert banner.

## 4. Reversible `FORGET` semantics

`FORGET` hides an item without deleting its graph history.
The item leaves `acting`, `surged`, `focus`, `stream`, and `deferred`, and GADHD removes its ID from `AppManifest.pinnedItemIDs`.

While an item stays in `Forgotten`, every remote comment, review, status change, and upstream reopen stays completely silent.
The sync engine still records incoming external events in the `events` table so deduplication stays accurate if the user restores the item later.
The item never resurfaces on its own.

A dedicated **Forgotten archive** view lists hidden items outside the main stream.
Selecting `UNFORGET` restores the item to `Idle` at the top of `stream` and records an `unforget` touch.

## 5. `ACT` workspace context (`WorkspaceBinding`)

`WorkspaceBinding` links an item or a repository to the local tools that the user opens when acting on it.

```swift
enum WorkspaceBindingScope: Codable, Hashable, Sendable {
    case item(taskID: String)
    case repository(canonicalKey: String) // e.g. "github:owner/repo" or "ado:org/project/repo"
}

struct WorkspaceBinding: Codable, Hashable, Sendable {
    let scope: WorkspaceBindingScope
    var webpageURL: URL?
    var workspaceFolderURL: URL?
    var folderBookmarkData: Data?
    var terminalCommand: String?
    var confirmedAt: Date
}
```

### Resolution and safe learning rules

1. Look up an `.item` binding first, then fall back to a `.repository` binding.
2. Never guess across unrelated local directories or bind a folder without consent.
3. Never overwrite or hijack an open editor window that shows another project.
4. Offer a candidate folder only when a local Git remote matches the repository inside a folder that the user approved.
5. Save a `WorkspaceBinding` only after the user selects or confirms the folder and any optional terminal command.

### Launch behavior on `ACT`

When the user selects `ACT`, GADHD runs these steps in order:

1. Transition the item to `Acting` (and run implicit `UN-ACT` on any prior `Acting` item) before launching external apps.
2. Open the webpage in the default browser, preferring `task.directCommentURL` when `attention` was active, else `binding.webpageURL ?? task.url`.
3. Open `binding.workspaceFolderURL` in VS Code via `vscode://file/<encoded-path>` or `code <path>` if the folder exists on disk. VS Code focuses the existing window for that exact folder or opens a separate window without hijacking another project.
4. Open or focus a terminal at `binding.workspaceFolderURL` and run `binding.terminalCommand` only when the user configured and confirmed that command.
5. Report any missing path or launch failure in `actionError` without rolling back the `Acting` state.

## 6. ADHD interaction dignity rule

Each explicit choice from the user counts as valid progress.
`ACT`, `UN-ACT`, `DEFER`, `FORGET`, `UNFORGET`, `DONE`, and `REOPEN` each append one touch event to the local `events` table (`InteractionLedger`).

- All choices on an item carry equal visual dignity and calm styling.
- Choosing `DEFER` or `FORGET` is an active curation step, never a failure.
- The bottom bar shows calm daily activity (for example, `Today 42m · 5 touched`) instead of completion scores.
- GADHD forbids overdue badges, red guilt counters, streak timers, and percentage-complete gauges.

## 7. Codebase gap map

The table below maps the audited Swift codebase to the target Autodo model.

| Area | Audited current code | Target Autodo model |
|---|---|---|
| Lifecycle enum (`DomainModels.swift`) | `AutodoLifecycleState`: `idle`, `working`, `waiting`, `done`. | `idle`, `acting`, `deferred`, `forgotten`, `done`. Migrate `working` to `acting` and `waiting` to `deferred`. |
| Lanes (`DomainModels.swift`, `AutodoStateMachine.swift`) | `AutodoLane`: `working`, `surged`, `focus`, `stream`, `waiting`, `done`. | `acting`, `surged`, `focus`, `stream`, `deferred`, `forgotten`, `done`. |
| Events (`AutodoStateMachine.swift`) | `startWork`, `pauseWork`, `finishWork`, `parkWaiting`, `reopen`, `acknowledgeAttention`, remote events. | `act`, `unAct`, `deferWork(until:at:)`, `forget`, `unforget`, `done`, `reopen`, `remoteHumanActivity`, `remoteStatusChange`, `remoteClosed`, `remoteOutOfScope`, `deferTimerExpired`. |
| Single-active rule (`GADHDAppModel.swift`) | `GADHDAppModel.startWork` loops over `.working` items and calls `.pauseWork`. | Pure batch function `AutodoStateMachine.act(on:allTasks:at:)` enforces implicit `UN-ACT` inside the engine. |
| Task fields (`DomainModels.swift`) | `WorkTask` lacks `deferUntil`. | Add `deferUntil: Date?` on `WorkTask` and `deferWindowSeconds` on `AppPreferences`. |
| SQLite schema (`SQLiteGraphStore.swift`) | Schema v2 (`nodes`, `edges`, `events`) has no `defer_until` column and no binding table. | Schema v3 adds `defer_until REAL` with partial index on `nodes`, `workspace_bindings` table, and touch query for `InteractionLedger`. Schema v4 adds `deleted_at REAL` for a reversible delete. |
| Row and hero UI (`MenuBarView.swift`) | `NowWorkingCard` shows `Pause` and `Done`; `WorkTaskRow` shows play, pin, comment, and context-menu `Waiting`. | Non-active rows expose `ACT`, `DEFER`, and `FORGET`. `Acting` card exposes `DONE`, `DEFER`, and implicit `UN-ACT` via another `ACT`. Add Forgotten archive drawer. |
| Workspace launch (`GADHDAppModel.swift`) | `openTask(_:preferCommentLink:)` calls `NSWorkspace.shared.open(url)` only. | `WorkspaceLauncher` resolves `WorkspaceBinding` and launches browser, VS Code folder, and optional terminal safely. |
| Sources (`DomainModels.swift`, `GADHDAppModel.swift`) | Closed 3-case `WorkSource` enum (`github`, `azureDevOps`, `local`) and direct client calls. | Extensible `WorkSourceAdapter` protocol emitting normalized `SourceSignal` values. |

## 8. Pluggable `WorkSourceAdapter` contract

One narrow protocol isolates every external or local source from the Autodo engine, the SQLite graph store, and the menu-bar UI.

```swift
enum SourceCapability: String, Codable, Hashable, Sendable {
    case poll
    case push
    case deepLink
    case workspaceHint
}

struct SourceDescriptor: Codable, Hashable, Sendable {
    let sourceID: String           // e.g. "github", "ado:my-org", "local:ideas", "mail:graph"
    let displayName: String
    let shortBadge: String
    let capabilities: Set<SourceCapability>
}

struct NormalizedWorkItem: Equatable, Sendable {
    let canonicalID: String
    let sourceID: String
    let kind: WorkItemKind
    let remoteState: WorkItemState
    let number: Int?
    let title: String
    let url: URL?
    let repositoryKey: String?
    let organization: String?
    let roles: [ParticipationRole]
    let labels: [String]
    let people: [String]
    let parent: ParentIssueReference?
    let remoteUpdatedAt: Date
    let createdAt: Date
    let wasHydrated: Bool
}

struct SourceStatusPatch: Equatable, Sendable {
    let remoteState: WorkItemState?
    let roles: [ParticipationRole]?
    let reviewStatus: ReviewerStatus?
    let labels: [String]?
    let summary: String
}

enum SourceSignal: Equatable, Sendable {
    case upsertItem(NormalizedWorkItem)
    case humanActivity(taskID: String, sourceID: String, activity: RemoteActivity)
    case statusChanged(taskID: String, patch: SourceStatusPatch, occurredAt: Date)
    case closedUpstream(taskID: String, state: WorkItemState, occurredAt: Date)
}

struct SourceSyncBatch: Equatable, Sendable {
    let signals: [SourceSignal]
    let openCanonicalIDs: Set<String>
    let isCompleteOpenSnapshot: Bool
}

protocol WorkSourceAdapter: Sendable {
    var descriptor: SourceDescriptor { get }
    func poll(
        watermarks: [String: Date],
        knownExternalEventIDs: Set<String>
    ) async throws -> SourceSyncBatch
    func signalStream() -> AsyncStream<SourceSignal>?
}
```

### How adapters connect with zero core changes

`GADHDAppModel` polls configured adapters and maps the four `SourceSignal` cases to `AutodoStateMachine` events.
- The runtime commits each completed source without waiting for other sources.
- Each source has separate errors, freshness, and baseline state.
- Batch validation rejects tasks that belong to another source.
- Only a complete open snapshot removes missing tasks.
- Initial imports store a cutoff for historical activity.
- A later human comment still raises attention during delayed hydration.
- Push integrations continue through the local API.
- The runtime does not subscribe to `signalStream()`.

Signal handling:

- `upsertItem` seeds new items or updates existing metadata without disturbing local state.
- `humanActivity` routes through `knownExternalEventIDs` to `RemoteHumanActivity` (or viewer self-activity). The engine prefixes the event ID with `sourceID` (`SourceSignal.scopedEventID(sourceID:rawEventID:)`), so two sources never share an event ID.
- `statusChanged` dispatches `RemoteStatusChange`, which wakes `Deferred` items and stays silent on `Forgotten` items.
- `closedUpstream` dispatches `RemoteClosed`. Absence from a complete `openCanonicalIDs` snapshot dispatches `RemoteOutOfScope`, because the source did not say that the item closed.

The core engine, the store in SQLite, and the three action buttons never inspect the concrete adapter type.

| Adapter | Status | Trigger mode | Signals emitted |
|---|---|---|---|
| `GitHubClient` | Current specialized path | Poll (Phase 1 discovery + Phase 2 hydration) | Provider snapshots |
| `AzureDevOpsClient` | Current specialized path per org | Poll | Provider snapshots |
| `createLocalIdea` | Current (`⌘N` quick capture) | In-app action | Local state transition |
| `MailSourceAdapter` | Future plug-in | Poll (Graph API or IMAP/JMAP) | `upsertItem`, `humanActivity`, `statusChanged` |
| `LocalFilesSourceAdapter` | Future plug-in | Push (`FSEvents` on user-selected folders) | `upsertItem`, `statusChanged`, `closedUpstream` |
| `NotificationBridgeAdapter` | Future plug-in | Push (Apple Shortcut, CLI hook, or local webhook) | `upsertItem`, `humanActivity` |

### macOS sandbox and TCC privacy boundaries

Future adapters on macOS face strict limits from the operating system.
GADHD documents these boundaries openly and avoids private APIs.

#### Apple Mail

Reading `~/Library/Mail/V*/MailData/Envelope Index` requires Full Disk Access under macOS TCC.
Direct reads of the Mail database fail inside the App Sandbox and rely on undocumented SQLite schemas.
GADHD recommends read-only Graph API or standard OAuth IMAP and JMAP adapters instead.
The Graph adapter can reuse your existing sign-in from Azure CLI or Entra.

#### Local files and `FSEvents`

Inside the App Sandbox, an app cannot watch arbitrary folders on disk.
The user selects each watched directory through `NSOpenPanel`.
GADHD then stores a security-scoped bookmark with `URL.bookmarkData(options: .withSecurityScope)`.
`FSEvents` runs read-only on those approved folders with debounce timers and ignore rules so build output does not flood the stream.

#### macOS Notification Center

macOS offers no public API for one app to read delivered notifications from other apps.
Reading databases for Notification Center requires Full Disk Access or private frameworks, fails under App Sandbox, and breaks across OS updates.
Reading banners through the Accessibility API (`AXUIElement`) requires broad consent in TCC and fails when Do Not Disturb is active.
GADHD rejects notification scraping.
Instead, an explicit `NotificationBridgeAdapter` accepts opt-in signals from user-owned Apple Shortcuts, local CLI commands, or localhost webhooks.
