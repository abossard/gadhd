---
type: decision
title: Item filters
description: One visible filter set for the global queue
status: resolved
---

# Item filters

## Decision

The global queue can filter by organization, repository, label, state, and issue type.
The default state is open.
No filter changes the active GitHub account.
The default visible scope is every accessible open assigned issue and pull request.

## Evidence

- Confirmed by abossard on 2026-12-08.
- The ADHD UX research recommends visible, editable filter state.

## Promotion

- Blocks: `AssignedItemFilters`, `FilterEditorView`
- Promoted to: `../_shared/requirements.md`

