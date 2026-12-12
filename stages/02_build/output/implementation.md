# Stage 1 implementation

Stage 1 is present in the `GADHD` Xcode target.

## Provider and AutoDo improvements

- The app polls configured adapters beside GitHub and ADO.
- Each adapter has source-scoped validation, baseline state, errors, and freshness.
- Complete snapshots remove missing work only from their own source.
- Ready sources update the queue while another source waits.
- GitHub follows separate role cursors and keeps capped or broken reads incomplete.
- Hydration attempts rotate within the existing 60-item budget, including after failed attempts.
- Incomplete activity histories remain eligible for another hydration attempt.
- Concurrent local commands keep their sessions without losing new remote activity.
- Late baseline hydration keeps historical comments quiet but shows later human comments.
- Local search supports GitHub-style qualifiers, phrases, and exclusions.
- Existing controls, sign-in paths, action buttons, and priority order stay unchanged.
- Work stays on `main` without branches, worktrees, staging, or commits.

## Delivered

- The popover supports native edge resizing and shows a corner indicator.
- Open in window changes the same host to a standard resizable macOS window.
- Closing that window returns to popover mode.
- A menu-bar click restores and focuses the native window, including when minimized.
- Drafts and active views remain in the same hosting controller.
- Native XCTest checks use isolated data, mouse drags, and retained screenshots.
- One global GitHub CLI account.
- Keychain token import and reconnect.
- A reconnect guard that rejects a silent account change.
- GraphQL reads for assigned issues and pull requests.
- Filters for organization, repository, label, state, and issue type.
- A global latest-update queue and one-step reset to all assigned work.
- Context from an immediate parent on each issue row.
- Menu-bar popover, manual refresh, filters, and Settings.
- Optional periodic refresh and icon-only menu-bar state.
- Parameterized tests for CLI import, filters, migration, GraphQL decoding, and stale writes.
- Recovery that preserves unreadable state until the user chooses reset.
- Keyboard selection, filter navigation, Settings activation, and Quit.
- A native macOS 26 translucent visual system with System, Light, and Dark comfort settings and scalable typography.
- A Right Now focus section for up to 3 pinned items, plus a Focus only toggle and Clear soft reset.
- Instant search (`⌘F`), an inline filter drawer, and removable filter chips without nested popovers.
- Clean text formatting: non-localized issue numbers, inline code formatting for matched backticks, and stripped label shortcodes.
- A compact content-sized GADHD Settings window with native grouped forms and the Command-Comma shortcut.

## Agents and merge

- `MergeForest` resolves each item to one lead. A task keeps `mergedInto`, and the store mirrors it as a `merged_into` edge.
- Merge, release, and make lead are undo steps. A refresh never removes `mergedInto`.
- Schema 5 adds `agent_id` and `meta_json` to `events`. Each agent event names one item and has the ID `agent:<agentID>:<idempotencyKey>`.
- Counts come from events. User touches and AGENT counts stay separate. A lead adds the counts of its members.
- `AgentOperations` runs every app operation for an agent with the same app commands as the UI. It checks the grant, scope, guards, idempotency, confirmation, and rate limit.
- `POST /mcp` speaks the Model Context Protocol over the loopback API. It supports the 2025-11-25 handshake and the 2026-07-28 stateless style, tools, resources, and Skills over MCP.
- `GET /mcp/server-card` is public. All other MCP requests need a bearer token that Settings creates.
- Settings has an Agents tab: scopes, confirm in GADHD, a token that shows once, four connection snippets, and the bundled skill.
- The queue shows `+N merged`, an inline drawer with Make lead and Release, a merge picker, `1 match?` suggestions, pending agent actions, and an undo strip.
- Buttons show ACT and DEFER counts. A quiet `Agent` count opens the drawer.
- `docs/mcp.md` describes the endpoint, scopes, and tools. `GADHD/Resources/Skill/gadhd/SKILL.md` guides agents.

Known gaps: the native UI tests did not run for this change, and the MCP server has no Apps views.

## Remaining setup

GitHub CLI must have an active account.
Run `./scripts/run-unsigned.sh --connect-github-cli` for the first connection.
The command uses an unsigned local build.

## Deferred work

The current-sprint view, dedicated actionable pull-request view, saved filter views, launch at login,
global shortcuts, VoiceOver verification, notarization, and release packaging remain.

