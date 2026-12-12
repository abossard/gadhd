# Provider, AutoDo, and presentation verification

Date: 2026-12-11.

## Command results

| Check | Result | Evidence |
|---|---|---|
| Generate the Xcode project | pass | `xcodegen generate --spec project.yml` exited zero |
| Build and run tests | pass | `xcodebuild test` passed 67 unit tests in 13 suites and two native UI tests |
| Native presentation | pass | Mouse drags changed both dimensions in both modes; detach, Settings, restore, focus, and close-to-popover checks passed |
| Visual inspection | pass | Inspected screenshots after both resize operations; content and the draft remain visible |
| Local links | pass | `python3 -I _tools/links.py` reported zero broken links |
| Requirements lint | pass with questions | The command exited zero with 12 questions about the existing requirements |
| Design matrices | pass | The existing matrix and both scoped matrices are decoupled |
| Blueprint | pass | The check reported `ready`, no errors, and no open decisions; its size exceeds the suggested target |
| Menu-bar configuration | pass | The built bundle has `LSUIElement = true`; the app delegate retains an `NSStatusItem` through `MenuBarWindowController` |
| Repository state | pass | Work remains unstaged on `main`; no branch or worktree was created |

The test command used `GADHD.xcodeproj`, scheme `GADHD`, configuration `Debug`, and destination `platform=macOS`.
The native UI runner used ad-hoc signing with `CODE_SIGN_IDENTITY=-`, `CODE_SIGN_STYLE=Manual`, and `CODE_SIGNING_ALLOWED=YES`.
The command set `CODE_SIGN_ENTITLEMENTS=` for this isolated test build.
Production entitlements remain unchanged.

The [native UI tests](../../../GADHDUITests/MenuBarWindowTests.swift) use temporary local data and disable remote sync.
`testResizing` uses macOS mouse drags and checks width and height changes.
It also checks that the draft stays unchanged.
`testDetachingFocusingAndClosingPreserveTheDraft` checks Settings, a minimized window, foreground activation, one native window, and return to popover mode.

## Requirement evidence

The requirement IDs refer to the [confirmed requirements](../../../_shared/requirements.md).

| Requirement | Test or inspection |
|---|---|
| FR1 Local filters | [AppModelTests](../../../GADHDTests/AppModelTests.swift): existing filter cases and 20 local search cases |
| FR2 Accurate sync | [GitHubClientTests](../../../GADHDTests/GitHubClientTests.swift): role cursors, overlap, caps, and broken pages; [NegotiatedFixesTests](../../../GADHDTests/NegotiatedFixesTests.swift): scoped complete snapshots |
| FR3 Bounded hydration | [GitHubClientTests](../../../GADHDTests/GitHubClientTests.swift): failed attempts, successful removals, and incomplete histories |
| FR4 Sessions and parents | [SQLiteGraphStoreTests](../../../GADHDTests/SQLiteGraphStoreTests.swift): session durations, daily totals, and ancestor traversal |
| FR5 Calm baselines | [NegotiatedFixesTests](../../../GADHDTests/NegotiatedFixesTests.swift): partial imports, delayed hydration, persisted cutoffs, and duplicate activity |
| FR6 Separate errors and freshness | [AppModelTests](../../../GADHDTests/AppModelTests.swift): independent ADO organizations; [NegotiatedFixesTests](../../../GADHDTests/NegotiatedFixesTests.swift): independent adapters and ready sources |
| FR7 Pins and Focus | [AppModelTests](../../../GADHDTests/AppModelTests.swift): escapable Focus and immediate updates after local actions |
| FR8 Calm presentation | [NegotiatedFixesTests](../../../GADHDTests/NegotiatedFixesTests.swift): ready-source presentation and relevant work above 1,000 stored items |
| FR9 Durable state | [NegotiatedFixesTests](../../../GADHDTests/NegotiatedFixesTests.swift): concurrent commands, newer refreshes, failed writes, and backups; [SQLiteGraphStoreTests](../../../GADHDTests/SQLiteGraphStoreTests.swift): reloads with 2,500 tasks |
| FR10 Independent authentication | [AccountSessionTests](../../../GADHDTests/AccountSessionTests.swift): CLI import and account-change rejection; [AzureDevOpsTests](../../../GADHDTests/AzureDevOpsTests.swift): CLI formats and authentication errors |
| FR11 Source adapters | [NegotiatedFixesTests](../../../GADHDTests/NegotiatedFixesTests.swift): injected adapters, separate baselines, invalid ownership, and source-scoped removals |
| FR12 Stable defer and wake-up | [AutodoStateMachineTests](../../../GADHDTests/AutodoStateMachineTests.swift): stable defer schedules; [LocalEventAPITests](../../../GADHDTests/LocalEventAPITests.swift): external activity wakes deferred work |
| FR13 Forgotten silence | [LocalEventAPITests](../../../GADHDTests/LocalEventAPITests.swift): Forgotten work stays silent; [AppModelTests](../../../GADHDTests/AppModelTests.swift): explicit restore |
| FR14 Confirmed workspace context | [AppModelTests](../../../GADHDTests/AppModelTests.swift): workspace selection and missing-folder behavior through a stub launcher |
| FR15 Equal progress | [AppModelTests](../../../GADHDTests/AppModelTests.swift): defer, forget, restore, and equal touches; [SQLiteGraphStoreTests](../../../GADHDTests/SQLiteGraphStoreTests.swift): stored touches and totals |
| FR16 Undo and redo | [UndoHistoryTests](../../../GADHDTests/UndoHistoryTests.swift): 100-step capacity, every action, persisted restoration, and no repeated launches |

## Agents and merge verification

Date: 2026-12-12.

| Check | Result | Evidence |
|---|---|---|
| Generate the Xcode project | pass | `xcodegen generate --spec project.yml` exited zero |
| Unit tests | pass | `xcodebuild ... -only-testing:GADHDTests test` passed 109 tests in 19 suites |
| Live MCP check | pass | An isolated app on port 48199 passed 32 checks with `curl` |
| Third-party MCP clients | pass | MCP Inspector CLI listed the read tools and called `gadhd_list_items`; Copilot CLI listed the items through a read-only token |
| In-process views | pass | `SwiftUIViewSnapshotTests` renders the new views in light and dark; the images were inspected |
| Local links | pass | `python3 -I _tools/links.py` reported zero broken links |
| Design matrices | pass | Level 1 and Level 1b are decoupled |
| Native UI tests | not run | The unsigned runner shows a macOS Gatekeeper dialog. Use the signing flags in the command section above, with the user present |

### Requirement evidence

| Requirement | Evidence |
|---|---|
| FR17 One-step agent access | [MCPServerTests](../../../GADHDTests/MCPServerTests.swift): handshakes for both protocol eras, tool lists, server card, skill digests; live check with MCP Inspector CLI and Copilot CLI |
| FR18 Agent work on the right item | [AgentOperationsIntegrationTests](../../../GADHDTests/AgentOperationsIntegrationTests.swift): one event per item, idempotent keys, no active interval; [SQLiteGraphStoreTests](../../../GADHDTests/SQLiteGraphStoreTests.swift): schema 5 migration and metadata projection |
| FR19 Counts on buttons | [SQLiteGraphStoreTests](../../../GADHDTests/SQLiteGraphStoreTests.swift): user and agent counts; [SwiftUIViewSnapshotTests](../../../GADHDTests/SwiftUIViewSnapshotTests.swift): count buttons and the Agent chip |
| FR20 Merge and release | [MergeForestTests](../../../GADHDTests/MergeForestTests.swift): seeded property sequences; [UndoHistoryTests](../../../GADHDTests/UndoHistoryTests.swift): merge undo; [MergeSuggestionsTests](../../../GADHDTests/MergeSuggestionsTests.swift): match rules |
| FR21 Agent grants | [AgentCatalogAndRegistryTests](../../../GADHDTests/AgentCatalogAndRegistryTests.swift): tokens, hash-only storage, scope and tool lists; [AgentOperationsIntegrationTests](../../../GADHDTests/AgentOperationsIntegrationTests.swift): scope matrix, confirm in GADHD, rate limit, one-step undo of an agent ACT |

## Limits

- Each GitHub search stops at 1,000 results and remains incomplete at that limit.
- GitHub hydration retries incomplete histories but does not traverse all older comments.
- ADO pagination and its existing comment limits remain unchanged.
- Polling adapters run beside the built-in clients; push integrations still use the local API.
- Built-in GitHub and ADO sign-in paths remain specialized.
- Periodic refresh remains off by default. This change does not add real-time updates.
- No live sign-in or remote-service test ran for this change.
- Native visual checks use XCTest, not Playwright.
- Multiple displays and full-screen Spaces remain untested.

