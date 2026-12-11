# Stage 1 implementation

Stage 1 is present in the `GADHD` Xcode target.

## Delivered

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

