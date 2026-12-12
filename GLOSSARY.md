# GitHub Workstream

This context defines the language for one global GitHub work view.

## Language

**GitHub Account**:
The GitHub identity that owns the active token and queue.
_Avoid_: Profile, user

**GitHub CLI Connection**:
The app connection that imports the active GitHub CLI token into macOS Keychain.
_Avoid_: OAuth app, browser sign-in

**Assigned Item**:
An open issue or pull request assigned to the active GitHub account.
_Avoid_: Inbox item, notification

**Assigned Queue**:
The global list of assigned items, sorted by the latest update.
_Avoid_: Inbox, feed

**Filter Set**:
The active organization, repository, label, state, and issue-type choices.
_Avoid_: Profile, account mode

**Current Sprint**:
The active GitHub Projects v2 iteration that contains assigned work.
_Avoid_: Milestone, release

**Immediate Parent**:
The GitHub parent issue directly above an issue in the native tree of sub-issues.
_Avoid_: Feature label, project field

**Agent**:
A program that works for the user and connects to GADHD with its own grant.
_Avoid_: Bot, user

**Agent Grant**:
The scope groups that the user gives to one agent, with a token that the user can revoke.
_Avoid_: Permission set, API key

**AGENT Count**:
The number of work records and operations that agents added to one item.
_Avoid_: Work count, activity score

**Lead**:
The visible item that holds merged items.
_Avoid_: Parent, master

**Member**:
An item that the user merged into a lead.
_Avoid_: Duplicate, child

**Merge**:
The action that hides a member inside a lead and deletes nothing.
_Avoid_: Collapse, delete duplicate

**Release**:
The action that restores a member to its exact earlier state.
_Avoid_: Unmerge, split

**Make Lead**:
The action that swaps a member with its direct lead.
_Avoid_: Promote, reorder

## Relationships

- One **GitHub Account** owns one **GitHub CLI Connection**.
- One **Assigned Queue** belongs to the active **GitHub Account**.
- One **Filter Set** changes the visible **Assigned Items** without changing the account.
- An issue may have one **Immediate Parent**.
- A **Current Sprint** can contain **Assigned Items**.
- A **Lead** holds zero or more **Members**. A **Member** has one **Lead**.
- An **Agent** has one **Agent Grant**. An **Agent Grant** can end at any time.
- An **AGENT Count** of a **Lead** includes the counts of its **Members**.

