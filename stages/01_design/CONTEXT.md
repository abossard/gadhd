# 01 design - confirm the product

One job: keep product decisions and the module order in one checked record.

## Inputs

- Reference (every run): `../../_shared/constraints.md`
- Reference (every run): `../../_shared/requirements.md`
- Reference (every run): `../../_shared/architecture.md`
- Reference (every run): `../../open-items/_index.md`

Do not load source code or build output.

## Process

1. Confirm every requirement has a range and a source.
2. Confirm the design matrix is at most decoupled.
3. Confirm every open item has a decision.
4. Write the build scope and order to `output/design.md`.

## Outputs

- `design.md` -> `output/`

## Check

Run `python3 path/to/adx.py frlint _shared/requirements.md`, then run the matrix command.
Write `check.md` with `pass` only when both commands succeed and the open index has no `open` status.

