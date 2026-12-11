---
type: decision
title: Assigned queue
description: Mixed open-item list and parent context
status: resolved
---

# Assigned queue

## Decision

The global queue mixes all accessible open assigned issues and pull requests.
The default state is open.
It sorts by latest update.
Issue rows show the immediate parent on a quiet second line.
Pull request rows use a native type symbol.
The app opens selected items in GitHub and performs no write action.

## Evidence

- Confirmed by abossard in rounds 4 and 5, then revised on 2026-12-08.
- The inline layout follows the local anti-slop design review.

## Promotion

- Blocks: `AssignedItemQueue`, `MenuBarView`
- Promoted to: `../_shared/architecture.md`

