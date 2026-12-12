# GADHD

![See your assigned work and choose one item. Active work, human replies, and recent work appear above untouched items.](docs/assets/banner.svg)

[Get started](#quick-start) · [Small manual](docs/manual.md) · [Design](#four-part-design)

GADHD shows your GitHub issues, GitHub pull requests, Azure DevOps pull requests, and personal ideas in one native macOS 26 app.
AutoDo shows active work first.
It puts new human activity and recent work above older items.

## How AutoDo works

```mermaid
flowchart LR
    GH["GitHub<br/>Issues and pull requests"]
    ADO["Azure DevOps<br/>Pull requests"]
    IDEAS["Personal ideas<br/>In-app notes"]
    EXT["More sources<br/>Polling adapters or<br/>local event bridges"]

    LOCAL["Local workspace<br/>Cached items, filters,<br/>and undo history"]
    LIST["Menu-bar stream<br/>One active item,<br/>replies, and recent work"]

    GH --> LOCAL
    ADO --> LOCAL
    IDEAS --> LOCAL
    EXT -.-> LOCAL
    LOCAL --> LIST

    classDef builtin fill:#1E293B,stroke:#64748B,stroke-width:1.5px,color:#F8FAFC;
    classDef extension fill:#1E1B4B,stroke:#818CF8,stroke-width:1.5px,stroke-dasharray:4 3,color:#F8FAFC;
    classDef core fill:#0F2942,stroke:#38BDF8,stroke-width:2px,color:#F8FAFC;
    classDef surface fill:#2E1A59,stroke:#A78BFA,stroke-width:2px,color:#F8FAFC;

    class GH,ADO,IDEAS builtin;
    class EXT extension;
    class LOCAL core;
    class LIST surface;
```

| Action | Result |
|---|---|
| **ACT** | Make this item active. The previous item stays near the top. |
| **DEFER** | Hide this item until its return time. Human activity can return it sooner. |
| **FORGET** | Hide this item until you restore it. |

The first import does not mark old comments as new activity.
Filters use cached items and make no remote requests.
You can add a polling adapter without changing core behavior or item buttons.
The [small manual](docs/manual.md) covers daily use, keyboard controls, and the native window.

## Four-part design

![Four-part design matrix. Source intake affects all four goals. Fetching affects collection size, filtering, and attention. Filters affect filtering and attention. Attention order affects only attention.](docs/assets/design-matrix.svg)

This diagram shows four goals.

<details>
<summary>Read the matrix as a table</summary>

| What the app must do | Source intake | Fetch schedule | Local filters | Attention order |
|---|:---:|:---:|:---:|:---:|
| **Add new providers** | ● | · | · | · |
| **Read large collections** | ● | ● | · | · |
| **Filter cached work** | ● | ● | ● | · |
| **Show active work and recent activity** | ● | ● | ● | ● |

A filled `●` mark means that this part can change the result in that row.
A `·` mark means that this part does not change that result.
Read the columns from left to right.
A change to a later part does not change an earlier goal.

</details>

The [full design](_shared/requirements.md) includes the 16-requirement matrix.

## Quick start

### Prerequisites

- macOS 26 or later
- Xcode with `xcodebuild`
- `xcodegen`
- GitHub CLI (`gh`)
- Azure CLI (`az`), optional for Azure DevOps pull requests

### Run the app

1. Sign in to GitHub with `gh auth login`.
2. Sign in to Azure with `az login` if you use Azure DevOps.
3. Run `./scripts/run-unsigned.sh --connect-github-cli` to build and start the app.
4. Open **Settings** to connect Azure DevOps organizations if you use them.
5. Run `./scripts/run-unsigned.sh` for later launches.

## Limits and privacy

GADHD sends only read requests to GitHub and Azure DevOps.
Your work list, session history, and filters stay on your Mac.
Credentials stay in macOS Keychain or Azure CLI.
Periodic refresh stays off by default.
GADHD updates when you refresh and does not run in real time.

Each GitHub search stops at 1,000 results.
GADHD does not fetch all older GitHub comments.
Azure DevOps queries also have page limits and comment limits.
GADHD keeps existing items when a refresh returns incomplete data.

GADHD is a tool for organizing work.
It does not diagnose, treat, or improve ADHD.

