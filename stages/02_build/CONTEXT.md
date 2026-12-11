# 02 build - build the thin slice

One job: connect the confirmed requirements to a runnable local app.

## Inputs

- Working (this run): `../01_design/output/design.md`
- Reference (every run): `../../_shared/architecture.md`
- Reference (every run): `../../_shared/state-contracts.md`
- Reference (every run): `../../_shared/constraints.md`
- Reference (every run): `../../GLOSSARY.md`
- Reference (every run): `../../open-items/_index.md`

Do not load unrelated design research or the whole code tree at once.

## Process

1. Build modules in the confirmed matrix order.
2. Keep all GitHub side effects in the client and account session modules.
3. Keep filtering and normalization calculations in the queue module.
4. Keep credentials out of the app manifest.
5. Keep the menu-bar view to one queue and one primary action.
6. Write the completed slice and known gaps to `output/implementation.md`.

## Outputs

- `implementation.md` -> `output/`

## Check

The Stage 3 verification stage writes the build and test verdict.

