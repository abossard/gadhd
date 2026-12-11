# GADHD build flow

The flow is: confirm the product, build one thin slice, verify the complete path.

| Stage | Job |
|---|---|
| `01_design` | Confirm needs and ownership |
| `02_build` | Build the menu-bar slice |
| `03_verify` | Test the data path and app |

Each stage reads its own `CONTEXT.md` and stops at one check.
Stable rules live in `_shared/`.
Stage results live in each stage's `output/` folder.

