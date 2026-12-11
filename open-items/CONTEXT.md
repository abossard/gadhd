# Open items

One record captures one product or delivery decision.

## Inputs

- Reference (every run): `../_templates/open-item.md`
- Reference (every run): `../_shared/requirements.md`

## Process

1. Copy the template for each new decision.
2. Record the options, chosen option, evidence, and blocked work.
3. Set `status: resolved` when the product decision is complete.
4. Promote the decision to one shared file or one code module.
5. Run `python3 -I _tools/index.py open-items`.

## Outputs

- `*.md` -> this folder
- `_index.md` -> this folder

## Check

The generated index must contain no record with `status: open`.

