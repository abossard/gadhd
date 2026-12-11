# Completion plan

This list shows what Stage 1 delivers and what remains for the complete product.

## 1. Stage 1 - global menu-bar queue

Done in code:

- Native Swift menu-bar app on macOS 26.
- One active GitHub CLI account with no profile switch.
- GitHub CLI token import and macOS Keychain storage.
- Safe account-change rejection during reconnect.
- Open assigned issues and pull requests in latest-update order.
- Filters for organization, repository, label, state, and issue type.
- One visible active-filter summary and one-step return to all assigned work.
- Immediate parent context on issue rows.
- Read-only browser open, copy link, and parent actions.
- App and GitHub Settings.
- Refresh on panel open, manual refresh, and optional silent refresh.
- Icon-only menu-bar state with a distinct error symbol.
- Strict concurrency tests for CLI import, filters, state migration, and stale responses.

First-run setup:

1. Sign in with `gh auth login`.
2. Run `./scripts/run-unsigned.sh --connect-github-cli`.
3. Confirm the GitHub login in Settings.

## 2. Current sprint

Remaining:

- Check that the CLI token includes `project`.
- Query `Issue.projectItems` for Project v2 iteration values.
- Compare the date range of the active iteration with the local date.
- Add the Current sprint view.
- Keep Project Draft Issues out until explicit project selection exists.
- Add parameterized date-boundary and pagination tests.

Exit:

- Items in the active iteration appear.
- Items outside the active iteration do not appear.
- A missing project scope produces a clear Settings action.

## 3. Actionable pull requests

Remaining:

- Query pull requests authored, assigned, or review-requested for the account.
- Merge duplicate roles.
- Apply the same global filter set.
- Show a quiet review-state line.
- Keep pull requests with draft status visible by default.
- Add role-merge and filter tests.

Exit:

- Every actionable pull request appears once.
- Excluded scope does not appear.
- The queue remains read-only.

## 4. Filter views

Remaining:

- Add optional named saved filter views without account switching.
- Add a fast filter search.
- Add undo for filter clear.
- Add warnings for organization coverage in saved scopes.
- Add cache retention and secure local reset controls.

Exit:

- A saved view changes filters only.
- A saved view never changes the account or token.
- A stale token scope stays visible as a coverage warning.

## 5. Menu-bar and accessibility polish

Remaining:

- Add launch at login with `SMAppService`.
- Add a user-set global shortcut.
- Verify VoiceOver order in the popover and Settings.
- Verify keyboard selection, filter editing, and the parent action.
- Test with large text and high contrast.
- Run workflow usability checks without medical claims.

Exit:

- The queue works with keyboard and VoiceOver.
- No text or control clips at large text sizes.
- High-frequency open actions do not animate.

## 6. Release package

Remaining:

- Select the final Developer ID team.
- Validate the Data Protection Keychain entitlement in a signed build.
- Add notarization.
- Add update signing and rollback rules.
- Add the app icon and Mac package.
- Record token import and removal behavior.

Exit:

- A notarized app installs on a clean Mac.
- GitHub CLI token import, Keychain reuse, and sign-out work after restart.
- The app opens without a Dock icon.

