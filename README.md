# GADHD

GADHD is a native macOS 26 menu-bar app that collects work into one calm stream.

## What works today

The current Swift 6 app runs locally on macOS 26 with zero external packages.

- Connects your active GitHub CLI account and stores its token in macOS Keychain.
- Connects Azure DevOps organizations through `az login` without changing your active subscription.
- Syncs GitHub assigned issues, GitHub pull requests, and Azure DevOps pull requests.
- Captures personal ideas with inline `#tag` and `@person` tokens (`⌘N`).
- Undoes and redoes your last 100 actions (`⌘Z`, `⇧⌘Z`). The History view lists each step. Click a step to jump to it.
- Runs the five-state Autodo engine (`Idle`, `Acting`, `Deferred`, `Forgotten`, `Done`) stored in a local SQLite3 graph (`graph.sqlite`).
- Exposes three low-cognitive item actions (`ACT`, `DEFER`, `FORGET`) plus implicit `UN-ACT` and `DONE` on the active item.
- Opens confirmed `WorkspaceBinding` tools (webpage, VS Code folder, and optional terminal command) when you select `ACT`.
- Computes one bounded `deferUntil` timestamp on `DEFER` and wakes items on timer expiry or remote changes.
- Hides `Forgotten` items silently until you restore them from the Forgotten archive.
- Records every user touch (`InteractionLedger`) and displays calm daily progress (`Today 42m · 5 touched`) with zero guilt badges.
- Accepts external events on `127.0.0.1` (`POST /v1/signals`, `POST /v1/events`, `GET /v1/tasks`, `GET /v1/health`) with browser CSRF and DNS rebinding protection.
- Supports exchangeable databases and test startup flags (`--db-path`, `--manifest-path`, `--api-port`, `--disable-remote-sync`).
- Filters locally by source, kind, role, state, organization, repository, issue type, and label with `⌘F` search and **Right Now** focus.

## Next pluggable adapters

The `WorkSourceAdapter` (`SourceSignal`) contract is ready for more local and cloud sources without changes to the engine or UI.
Read the full specification in [docs/autodo-interaction-spec.md](docs/autodo-interaction-spec.md) and API guide in [docs/local-event-api.md](docs/local-event-api.md).

- **Mail (`MailSourceAdapter`):** Read-only Graph API or IMAP adapter.
- **Local files (`LocalFilesSourceAdapter`):** `FSEvents` watcher on user-selected folders with security-scoped bookmarks.
- **Notifications (`NotificationBridgeAdapter`):** Push signals from Apple Shortcuts or local CLI hooks via `POST /v1/signals`.

### Pluggable sources to Autodo stream

```mermaid
flowchart LR
    GH["GitHub<br/>Issues and PRs"]
    ADO["Azure DevOps<br/>Active PRs"]
    IDEAS["Local ideas<br/>Quick capture"]
    MAIL["Mail (pluggable)<br/>Graph or IMAP"]
    FILES["Local files (pluggable)<br/>FSEvents"]
    NOTIF["Local bridges (pluggable)<br/>Shortcuts or webhooks"]

    ADAPTER["WorkSourceAdapter<br/>SourceSignal: upsert, activity,<br/>status, closed"]
    CORE["Autodo FSM and SQLite graph<br/>Pure transitions, deferUntil,<br/>InteractionLedger"]
    UI["Calm 3-action stream<br/>Idle: ACT, DEFER, FORGET<br/>Acting: DONE, DEFER, UN-ACT"]

    GH --> ADAPTER
    ADO --> ADAPTER
    IDEAS --> ADAPTER
    MAIL -.-> ADAPTER
    FILES -.-> ADAPTER
    NOTIF -.-> ADAPTER
    ADAPTER --> CORE
    CORE --> UI

    classDef current fill:#1e293b,stroke:#94a3b8,stroke-width:1.5px,color:#ffffff;
    classDef future fill:#27272a,stroke:#a1a1aa,stroke-width:1.5px,stroke-dasharray:4 3,color:#f4f4f5;
    classDef contract fill:#0f766e,stroke:#5eead4,stroke-width:1.5px,color:#ffffff;
    classDef core fill:#1d4ed8,stroke:#93c5fd,stroke-width:2px,color:#ffffff;
    classDef surface fill:#047857,stroke:#6ee7b7,stroke-width:1.5px,color:#ffffff;

    class GH,ADO,IDEAS current;
    class MAIL,FILES,NOTIF future;
    class ADAPTER contract;
    class CORE core;
    class UI surface;
```

### Autodo state and action flow

```mermaid
flowchart TD
    IDLE["Idle<br/>Actions: ACT, DEFER, FORGET"]
    ACTING["Acting (single active item)<br/>Actions: DONE, DEFER, implicit UN-ACT"]
    DEFERRED["Deferred<br/>Stored deferUntil in SQLite"]
    FORGOTTEN["Forgotten<br/>Silent archive view"]
    DONE["Done<br/>Completed or closed upstream"]

    IDLE -->|"ACT"| ACTING
    ACTING -->|"Implicit UN-ACT<br/>ACT on another item"| IDLE
    IDLE -->|"DEFER<br/>One bounded delay"| DEFERRED
    ACTING -->|"DEFER<br/>Seals session"| DEFERRED
    DEFERRED -->|"deferUntil expires<br/>or remote change"| IDLE
    IDLE -->|"FORGET"| FORGOTTEN
    FORGOTTEN -->|"UNFORGET<br/>Explicit restore"| IDLE
    ACTING -->|"DONE"| DONE
    DONE -->|"REOPEN"| IDLE

    classDef idle fill:#1e293b,stroke:#94a3b8,stroke-width:1.5px,color:#ffffff;
    classDef acting fill:#1d4ed8,stroke:#93c5fd,stroke-width:2px,color:#ffffff;
    classDef deferred fill:#92400e,stroke:#fbbf24,stroke-width:1.5px,color:#ffffff;
    classDef forgotten fill:#27272a,stroke:#a1a1aa,stroke-width:1.5px,color:#f4f4f5;
    classDef done fill:#047857,stroke:#6ee7b7,stroke-width:1.5px,color:#ffffff;

    class IDLE idle;
    class ACTING acting;
    class DEFERRED deferred;
    class FORGOTTEN forgotten;
    class DONE done;
```

### Action reference

Every interaction records a touch in the local ledger and carries equal visual weight.
GADHD never displays overdue badges, red guilt counters, or completion percentages.

| Action | Available on | What it does | Why it counts as progress |
|---|---|---|---|
| `ACT` | Non-active items | Starts the item, runs implicit `UN-ACT` on any prior active item, and opens confirmed `WorkspaceBinding` tools. | Records an `act` touch and starts tracked work time. |
| `UN-ACT` | Implicit on `Acting` | Runs when you choose `ACT` on another item, seals elapsed time, and returns the prior item to the top of the stream. | Records an `un_act` touch and keeps partial work ready without penalty. |
| `DEFER` | `Idle` and `Acting` | Stores one bounded random `deferUntil` in SQLite, hides the item until the timer expires, and wakes it on remote changes. | Records a `defer` touch as an intentional choice to protect focus. |
| `FORGET` | Non-active items | Moves the item to the silent Forgotten archive where remote comments and status changes stay quiet until `UNFORGET`. | Records a `forget` touch as deliberate scope cleanup. |
| `DONE` | `Acting` and open items | Seals any open session, clears active attention, and moves the item out of the open stream. | Records a `done` touch and preserves full graph history. |

## Setup

1. Run `gh auth login` for GitHub and `az login` for Azure DevOps.
2. Run `./scripts/run-unsigned.sh --connect-github-cli`.
3. Open **Settings -> Azure DevOps** to connect detected or custom organizations (for example `my-org`).

For later launches, run `./scripts/run-unsigned.sh`.

## Build and test

1. Run `xcodegen generate --spec project.yml`.
2. Build or run the `GADHD` scheme in Xcode 27.2 or later (macOS 26.0+, Swift 6).
3. Run the `GADHDTests` target.

## Design

- [docs/autodo-interaction-spec.md](docs/autodo-interaction-spec.md) defines the five-state Autodo model and pluggable `WorkSourceAdapter` contract.
- [docs/local-event-api.md](docs/local-event-api.md) defines the loopback JSON API and the launch options.
- [GLOSSARY.md](GLOSSARY.md) defines the product terms.
- [_shared/requirements.md](_shared/requirements.md) holds the confirmed requirements and verified Axiomatic design matrix.
- [_shared/architecture.md](_shared/architecture.md) holds the module and state rules.
- [docs/adhd-ux-research.md](docs/adhd-ux-research.md) records the attention-safe UX findings.
- [docs/adhd-visual-design-research.md](docs/adhd-visual-design-research.md) records the visual ergonomics and typography research.

## Data and claims

Task state, session history, and filters stay on the Mac in `~/Library/Application Support/com.abossard.GADHD/`.
Tokens stay in macOS Keychain or Azure CLI.
GADHD sends read-only requests to GitHub.com and `dev.azure.com`.

GADHD is a tool for organizing work.
It does not diagnose, treat, or improve ADHD.

