# 03 verify - verify the app

One job: prove the Stage 1 data path, state rules, and app build.

## Inputs

- Working (this run): `../02_build/output/implementation.md`
- Reference (every run): `../../_shared/state-contracts.md`
- Reference (every run): `../../_shared/requirements.md`

Do not load the chat or prior session history.

## Process

1. Run `xcodegen generate --spec project.yml`.
2. Run `xcodebuild -project GADHD.xcodeproj -scheme GADHD -configuration Debug -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO test`.
3. Run `python3 -I _tools/links.py`.
4. Inspect the built `.app` bundle for `LSUIElement` and the menu-bar scene.
5. Write facts and any remaining gap to `output/verification.md`.

## Outputs

- `verification.md` -> `output/`
- `check.md` -> `output/`

## Check

The verification file must map each Stage 1 requirement to a test or inspection result.
`check.md` starts with `pass` only when every command exits zero and every requirement has evidence.

