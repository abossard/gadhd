---
type: decision
title: Refresh and menu-bar indicator
description: Calm update behavior and menu-bar state
status: resolved
---

# Refresh and menu-bar indicator

## Decision

The app refreshes when the panel opens and when the user selects Refresh.
Periodic refresh is off by default.
The user can select 5, 15, 30, or 60 minutes.
The menu-bar icon has no numeric count.
It can change to a non-numeric error symbol.

## Evidence

- Confirmed by abossard in rounds 3, 5, and 6.
- The behavior follows the sources in `../_shared/adhd-design.md`.
- The updated queue rules follow `../docs/adhd-ux-research.md`.

## Promotion

- Blocks: `GADHDAppModel`, `MenuBarView`
- Promoted to: `../_shared/adhd-design.md`

