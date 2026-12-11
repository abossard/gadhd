# Stage 1 design

Stage 1 builds one global GitHub account and assigned queue.
It ends with a local unsigned macOS menu-bar app.

Build order:

1. GitHub CLI account import
2. Keychain token storage
3. GraphQL assigned-item queue
4. Global filter calculation
5. Menu-bar queue and Settings

The first check covers token import, account isolation, all assigned items, filter behavior,
parent context, stale-response rejection, and menu-bar launch.

The sprint reader and dedicated pull-request reader stay in later slices.

