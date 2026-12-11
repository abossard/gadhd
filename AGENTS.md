# GADHD

GADHD is a local macOS menu-bar app that gives one calm view of assigned GitHub work.

## Where things live

| Need | Read |
|---|---|
| Product terms | [GLOSSARY.md](GLOSSARY.md) |
| Confirmed design | [_shared/architecture.md](_shared/architecture.md) |
| Requirements and design matrix | [_shared/requirements.md](_shared/requirements.md) |
| Shared rules | [_shared/constraints.md](_shared/constraints.md) |
| Open and resolved decisions | [open-items/_index.md](open-items/_index.md) |
| Stage work | [CONTEXT.md](CONTEXT.md) |
| Build the app | [stages/02_build/CONTEXT.md](stages/02_build/CONTEXT.md) |
| Verify the app | [stages/03_verify/CONTEXT.md](stages/03_verify/CONTEXT.md) |

## Route

- Work on `main` only. Do not create branches or worktrees.
- Start product work at [stages/01_design/CONTEXT.md](stages/01_design/CONTEXT.md).
- Build only after the design check passes.
- Do not advance a stage while its check fails.
- Run `python3 -I _tools/index.py open-items` after an open-item change.
- Run `python3 -I _tools/links.py` after a workspace-structure change.

