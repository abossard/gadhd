# Provider and AutoDo design

The user confirmed provider flexibility, rich local GitHub filters, and useful attention among 1,000 items.
The user selected GitHub-style search with the current controls.
GPT 6.1 Terra reviewed the design with max reasoning and the requested long-context setting.
Keep the existing sign-in paths, state machine, store, action buttons, and rank order.

## Requirements and ranges

| FR | Requirement | Range |
|---|---|---|
| FR1 | Add work providers independently | New adapters need no engine, schema, or action-button branch |
| FR2 | Read large work collections | Follow discovery pages within provider limits; incomplete snapshots never remove missing work |
| FR3 | Select relevant cached work | Support phrases, field qualifiers, and exclusions without remote requests |
| FR4 | Return relevant work to attention | Keep acting work, human surges, and work reentry above untouched work among 1,000 items |

All four requirements come from the user request on 2026-12-11.
Existing baseline, Forgotten, undo, and account rules remain constraints.

## Design matrix

| FR | DP1 Source ingestion | DP2 Discovery schedule | DP3 Local query | DP4 Existing attention |
|---|---|---|---|---|
| FR1 | X | 0 | 0 | 0 |
| FR2 | X | X | 0 | 0 |
| FR3 | X | X | X | 0 |
| FR4 | X | X | X | X |

Class: decoupled. The matrix tool gives the sequence DP1, DP2, DP3, DP4.
Source commits control removal and metadata.
Discovery controls which cached items and activities reach filters.
Explicit filters control the visible scope before attention ordering.

## Build scope

1. Connect adapters through source-scoped commits behind the existing mutation gate.
2. Keep local commands and remote activity when their saves overlap.
3. Keep historical baseline activity quiet without suppressing later comments.
4. Follow independent GitHub role cursors and rotate bounded hydration tries.
5. Add GitHub-style local search without new controls.
6. Check attention behavior and persistence with 1,000 items.

Keep GitHub and ADO authentication specialized.
Keep periodic refresh off by default.
Do not add importance scores, overdue metrics, or automatic filter overrides.
ADO pagination and complete GitHub comment-history traversal remain outside this slice.

## Resizable presentation

The user confirmed these goals on 2026-12-11.
The IDs in this section apply only to presentation.

- FR1: Resize the popover and its content.
- FR2: Switch the same content between popover and native window.
- FR3: Route menu-bar clicks to the current presentation.

| FR | DP1 Flexible content | DP2 One window owner | DP3 Menu-bar action |
|---|---|---|---|
| FR1 | X | 0 | 0 |
| FR2 | X | X | 0 |
| FR3 | 0 | X | X |

The sequence is flexible content, one window owner, then the menu-bar action.
FR2 uses the flexible content in both modes.
FR3 reads the current mode from the window owner.
A closed native window returns the owner to popover mode.
The next menu-bar click opens that popover.
A click while the native window exists restores and focuses that window.
Both modes keep one hosting controller, including the current draft and filters.
Task state, providers, storage, and the Settings scene remain unchanged.

## Agents and merge

The user confirmed these goals on 2026-12-12 and chose the decisions in the research memo.
The IDs in this section are FR17 to FR21 and DP17 to DP21 in `_shared/requirements.md`.

| FR | DP20 Merge forest | DP21 Agent scopes | DP17 Agent gateway | DP18 Item metadata ledger | DP19 Action counts |
|---|---|---|---|---|---|
| FR20 | X | 0 | 0 | 0 | 0 |
| FR21 | 0 | X | 0 | 0 | 0 |
| FR17 | 0 | X | X | 0 | 0 |
| FR18 | 0 | 0 | X | X | 0 |
| FR19 | X | 0 | 0 | X | X |

Class: decoupled. The matrix tool gives the sequence DP20 and DP21, DP17, DP18, DP19.

Decisions:

- One agent event names one item. An agent that works on many items sends many events.
- The button shows an AGENT count. It counts agent work records and operations that an agent ran for the user.
- ACT, DEFER, and the other touch counts stay user-only.
- An agent can run every app operation, if the user gave its grant the scope group.
- Scope groups are `read`, `meta`, `work`, `lifecycle`, `merge`, and `undo`.
- A new token has the groups that the user selects. The default selection is `read`, `meta`, and `work`.
- The server holds an agent action in the app when the user chose "confirm in app" for its group.
- A merge stores `mergedInto` on the member. The lead is the root. A member never leaves the store.
- Merge, release, and make lead are undo steps. Counts have no time limit.
- The server speaks the Model Context Protocol over loopback HTTP and never writes to GitHub or Azure DevOps.
- Model Context Protocol Apps stay out of this slice. A skill file and the server instructions guide agents.

Build order: pure merge forest and scope calculations, store schema 5, app commands with agent actors, MCP endpoint, merge presentation and Settings.

