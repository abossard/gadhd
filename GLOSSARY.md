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

## Relationships

- One **GitHub Account** owns one **GitHub CLI Connection**.
- One **Assigned Queue** belongs to the active **GitHub Account**.
- One **Filter Set** changes the visible **Assigned Items** without changing the account.
- An issue may have one **Immediate Parent**.
- A **Current Sprint** can contain **Assigned Items**.

