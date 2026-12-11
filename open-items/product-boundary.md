---
type: decision
title: Product boundary
description: Native macOS menu-bar app with a local Stage 1 package
status: resolved
---

# Product boundary

## Decision

The app is named GADHD.
It supports macOS 26 or later.
Stage 1 is an unsigned local app, not a notarized release or Mac App Store package.
Stage 1 is read-only.

## Evidence

- Confirmed by abossard in rounds 6 and 7, then revised on 2026-12-08.

## Promotion

- Blocks: `Stage 1 shell`
- Promoted to: `../_shared/constraints.md`

