# GADHD

Work in small steps without clearing your whole backlog.
GADHD is a native menu-bar app for macOS 26.
It gathers GitHub issues, GitHub pull requests, Azure DevOps pull requests, and personal ideas in one calm list.
AutoDo keeps active work, new human activity, and recent work at the top.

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

- **`ACT`:** Start one item now. When you select `ACT` on a new item, GADHD pauses the previous item and keeps it near the top.
- **`DEFER`:** Set an item aside for later. It returns when the delay ends, or sooner when a person replies or changes the item.
- **`FORGET`:** Hide an item silently. Remote comments, status updates, and reopened items stay quiet until you restore the item.
- **Calm progress:** Finish an item with `DONE`, or undo and redo your last 100 actions. GADHD records every choice as equal progress, with no overdue badges or red counters.
- **Quiet imports and local search:** Initial imports stay quiet so older comments do not move items to the top. Rich GitHub-style filters accept phrases, exclusions, and field qualifiers without remote requests.
- **More sources:** You can add polling adapters for other sources without changes to core behavior or item buttons.

## Four-part design

This table shows four parts of the design: providers, large collections, local filters, and attention.
It is not the full 16-requirement matrix.

| What the app must do | Source intake | Fetch schedule | Local filters | Attention order |
|---|:---:|:---:|:---:|:---:|
| **Add new providers** | ● | · | · | · |
| **Read large collections** | ● | ● | · | · |
| **Filter cached work** | ● | ● | ● | · |
| **Return relevant work to attention** | ● | ● | ● | ● |

A filled `●` mark means that this part can change the result in that row.
A `·` mark means that this part does not change that result.
Read the columns from left to right.
A change to a later part does not change an earlier goal.

```mermaid
flowchart LR
    S1["1. Source intake"] --> S2["2. Fetch schedule"] --> S3["3. Local filters"] --> S4["4. Attention order"]

    classDef step1 fill:#0F2942,stroke:#38BDF8,stroke-width:1.5px,color:#F8FAFC;
    classDef step2 fill:#162A52,stroke:#60A5FA,stroke-width:1.5px,color:#F8FAFC;
    classDef step3 fill:#232056,stroke:#818CF8,stroke-width:1.5px,color:#F8FAFC;
    classDef step4 fill:#2E1A59,stroke:#A78BFA,stroke-width:2px,color:#F8FAFC;

    class S1 step1;
    class S2 step2;
    class S3 step3;
    class S4 step4;
```

Read the [full design matrix for all 16 requirements](_shared/requirements.md).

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
When a snapshot is incomplete, GADHD keeps existing items instead of removing them.

GADHD is a tool for organizing work.
It does not diagnose, treat, or improve ADHD.

