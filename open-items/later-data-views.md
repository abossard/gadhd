---
type: decision
title: Later data views
description: Sprint and actionable pull-request stages
status: resolved
---

# Later data views

## Decision

The sprint view reads the active Projects v2 iteration.
It discovers projects from assigned issues.
It excludes Project Draft Issues until explicit project selection exists.

The pull-request view shows open pull requests that the account authors, owns by assignment, or has a review request for.
The global filter set filters both views.

## Evidence

- Confirmed by abossard in rounds 1, 3, and 6.

## Promotion

- Blocks: `SprintReader`, `PullRequestReader`
- Promoted to: `../_shared/requirements.md`

