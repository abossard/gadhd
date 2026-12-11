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

## Remaining setup

GitHub CLI must have an active account.
Run `./scripts/run-unsigned.sh --connect-github-cli` for the first connection.
The command uses an unsigned local build.

## Deferred work

The current-sprint view, dedicated actionable pull-request view, saved filter views, launch at login,
global shortcuts, VoiceOver verification, notarization, and release packaging remain.

