---
type: decision
title: One global account
description: GitHub CLI authentication and no profile switch
status: resolved
---

# One global account

## Decision

GADHD has one global GitHub account.
It has no Work or Private account profile.
The app imports the active GitHub CLI token after a user action.
A reconnect for a different account stops with an explicit error.

## Evidence

- Confirmed on 2026-12-08.
- The active CLI account can read its target organizations.

## Promotion

- Blocks: `AccountSession`, `GitHubCLIAccount`
- Promoted to: `../_shared/architecture.md`

