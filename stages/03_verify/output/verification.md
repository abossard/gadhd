# Stage 1 verification

## Command results

| Check | Result | Evidence |
|---|---|---|
| Generate the Xcode project | pass | `xcodegen generate --spec project.yml` exited zero |
| Build and run unit tests | pass | All 22 tests across 6 suites pass under Swift 6 strict concurrency |
| ICM links | pass | Every local link and input resolves |
| Requirements lint | pass | Each functional requirement has one clear statement |
| Design matrix | pass | The Level 1 matrix is decoupled |
| Unsigned app launch | pass | GADHD remains active in the menu bar |
| GitHub CLI token import | pass | The app imported the active GitHub CLI account through `gh auth token` |
| Organization coverage | pass | The token organization list includes the target organization |
| Live queue read | pass | The app loaded open assigned issues and pull requests |
| Offscreen visual inspection | pass | Verified Light and Dark modes, focus cards, filter chips, the inline filter drawer, and Settings |

## Stage 1 evidence

- Global account, filters, migration, and stale responses:
  `GADHDTests/AppModelTests.swift`
- GitHub CLI import and account-change guard:
  `GADHDTests/AccountSessionTests.swift`
- GraphQL decoding, parent context, state, and SSO:
  `GADHDTests/GitHubClientTests.swift`
- Menu-bar scene:
  `GADHD/App/GADHDApp.swift`
- Filter and queue view:
  `GADHD/Views/MenuBarView.swift`

## Live boundary

The connected token comes from the active GitHub CLI account.
The public account name and organization list stay in local state.
The token stays in the legacy macOS Keychain for this unsigned build.

