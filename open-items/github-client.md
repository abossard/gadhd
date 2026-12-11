---
type: decision
title: GitHub client and authentication
description: Stage 1 GraphQL and GitHub CLI transport
status: resolved
---

# GitHub client and authentication

## Decision

Stage 1 uses `URLSession` with typed Codable GraphQL requests.
GitHub CLI supplies the active token.
No official Swift GitHub SDK provides the required GraphQL Projects path.
`octokit.swift` is REST-only and stays out of Stage 1.

## Evidence

- Confirmed by abossard on 2026-12-08.
- GitHub.com is the only Stage 1 host.

## Promotion

- Blocks: `GitHubClient`, `AccountSession`
- Promoted to: `../_shared/architecture.md`

