# GADHD state contracts

## State owners

| State | Owner | Write rule |
|---|---|---|
| Account, queue, filters, and preferences | `GADHDAppModel` | One main-actor writer uses an atomic file replace |
| Account token | `KeychainCredentialStore` | `AccountSession` writes or deletes it |
| Network refresh | `GADHDAppModel` | A generation check controls stale result commits |
| GitHub CLI import | `GitHubCLIAccount` | The user starts the import |

## Invariants

- The app has zero or one active account.
- Filters never change the active account.
- A token never enters the JSON state file.
- A reconnect for a different account is rejected before the old account changes.
- The raw queue contains only items from the active state read.
- The visible queue is the raw queue after one filter calculation.
- Sign-out clears the token, account, cache, and visible items.

## Retry rules

- A 401 response reimports the active GitHub CLI token once.
- A reimport for a different login stops with an explicit error.
- A failed reimport leaves the last queue visible.
- Refresh reads do not write to GitHub.

