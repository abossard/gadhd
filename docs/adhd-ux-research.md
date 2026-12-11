# ADHD-compatible UX for GADHD

Research date: 2026-12-08.

## Scope

This report covers one global GitHub account, one assigned-work queue, and filters for organization,
repository, label, state, and issue type.

The queue contains open assigned issues and pull requests by default.
The app imports a GitHub CLI token or accepts a token from the user.
This report does not claim that the app treats or improves ADHD.

## Evidence labels

- **Fact** means that a source states or demonstrates the claim.
- **Inference** combines a source with this product design.
- **Rule** states a concrete product choice.
- **Unknown** marks a limit in the evidence.

## Main decision

**Inference.** One global account is simpler than Work and Private profiles.
It removes a hidden account mode and gives one answer to “What is included?”

**Rule.** Keep one GitHub account and one active filter set.
Keep saved views only as named filter views.
Do not name them as account modes.

**Rule.** Keep “All assigned” visible so the user can return in one step.
Show the signed-in login and token coverage in Settings.

**Fact.** GitHub returns assigned issues from its issue endpoint.
Its open-state default matches the current queue.
It also returns pull requests because GitHub treats pull requests as issues.[^G1]

**Rule.** Do not treat a valid token as proof of full repository coverage.
A fine-grained token covers one selected user or organization.
Show missing coverage instead of an unexplained empty queue.[^G4]

## Authentication

**Fact.** `gh auth token` returns the token for the active GitHub CLI account.
It may refresh an eligible expiring token before it returns the token.[^G5]

**Inference.** GitHub CLI import is the least difficult path when an organization blocks custom OAuth apps.

**Rule.** Show the detected CLI login before token import.
Do not silently follow a later GitHub CLI account switch.

**Rule.** Store the imported token in macOS Keychain.
Never write the token to logs, crash reports, User Defaults, or queue files.[^A8]

**Rule.** Name token errors by cause:

- “Token expired. Reconnect.”
- “This organization is not available to this token.”
- “This token covers one resource owner.”

**Rule.** Preserve the account, filters, and list after reconnection.
Do not make the user rebuild the queue after a 401 response.

## Filter rules

**Fact.** W3C cognitive accessibility guidance supports familiar controls, clear relationships between controls and content,
short critical paths, and a small set of main choices.
It recommends a named control for extra choices.[^W1]

**Fact.** Apple recommends broad search first and refinement when needed.
Apple also recommends immediate feedback from search and filter changes.[^A4]

**Fact.** GitHub search can filter by assignee, organization, repository, label, state, and issue type.[^G2][^G3]

**Rule.** Use AND between filter dimensions.
Use OR within a multi-select dimension.
Keep this behavior visible in the editor.

**Rule.** Show Search, item kind, state, and scope first.
Put labels and issue type in one clearly named advanced control.

**Rule.** Keep the active scope in plain text above the list:

- “Open assigned items.”
- “Open assigned items in one organization.”
- “Open assigned bugs with the urgent label.”

**Rule.** Keep every active value visible as text or a chip.
Give every removal action an accessible name.

**Rule.** Place one “Clear filters” action next to the active filter summary.
Clear filters returns to all accessible open assigned issues and pull requests.

**Rule.** Scope repository and label choices to the selected owner.
Do not show hundreds of unrelated global values.

**Rule.** Explain that issue type applies to issues.
When issue type is active, say that pull requests are hidden.

**Rule.** Distinguish two empty states:

- No open assigned items exist.
- No items match the active filters.

## Queue rules

**Fact.** Apple recommends short, scannable list text and a stable visual hierarchy.[^A4]

**Fact.** W3C guidance recommends clear headings, white space, familiar patterns, and stable content positions.[^W1]

**Rule.** Use this row order:

1. Item type and title.
2. Repository and item number.
3. Immediate parent title for an issue.
4. Small state, issue type, label, and update metadata.

**Rule.** Keep the queue flat.
A nested outline can hide assigned work and add recovery steps.

**Rule.** Show no more than two labels in a row.
Expose all label names to VoiceOver.
Do not use color as the only state cue.

**Rule.** Sort by latest update first.
Do not use a hidden priority score.

## Parent context

**Fact.** GitHub supports one direct parent for an issue and up to eight hierarchy levels.
It supports up to 100 direct sub-issues.[^G3]

**Rule.** Show the immediate parent on a second line.
Put deeper ancestors and progress in a full window or on GitHub.

**Rule.** Treat issue type and parent as different concepts.
Do not call every parent a Feature.
Do not treat GitHub progress as a personal productivity score.

## State and refresh

**Fact.** Apple says that a transient popover should save work before it closes.
W3C guidance says that content should not move unexpectedly while a person uses it.[^A2][^W1]

**Rule.** Persist the last login, filters, sort, selected row, and scroll position.
Keep the active filter summary visible after every reopen.

**Rule.** Clear cached item content when the user signs out or changes account.

**Rule.** Show cached rows first and refresh in the background.
Keep the last selected row stable.
Do not insert updates above it while the user reads.

**Rule.** Use “Updates available” and let the user apply an update while the popover stays open.

**Rule.** Keep the last good queue after a failed refresh.
Show the age of that queue and one Retry action.

## Menu and keyboard

**Fact.** Apple usually recommends a menu for a menu-bar extra.
A popover fits only when the function set is too complex for a menu.[^A1]

**Inference.** Search and filters make GADHD too complex for a standard menu.
A constrained popover remains justified.

**Rule.** Use one popover level.
Move advanced saved-view management and deep hierarchy to a full window.

**Rule.** Keep these keyboard paths:

- Command-F focuses search.
- Up and Down move between rows.
- Return opens the selected item.
- Command-R refreshes.
- Command-Comma opens Settings.
- Escape closes the popover.

**Fact.** WCAG requires keyboard operation, logical focus order, visible focus, and named control roles and values.[^W2]

**Rule.** Preserve focus during refresh.
Expose selected, busy, filtered, and disabled states to VoiceOver.
Announce “N matching items,” not every refreshed row.

## Counts and feedback

**Fact.** A large study found that notification badges drew attention.[^P5]

**Inference.** A count is an attention cue, not neutral decoration.

**Rule.** Do not badge the menu-bar icon with the full open-task count.
Prefer no badge by default.

**Rule.** Use a visible count only when its meaning is clear:

- “14 matching items.”
- “Filters, 3 active.”
- “2 updates available.”

**Rule.** Use neutral feedback:

- “Refreshing.”
- “Updated.”
- “3 items changed.”
- “Last checked two minutes ago.”

**Rule.** Avoid streaks, overdue pressure, and blame.
Do not say “Behind,” “Caught up,” “Ignored,” or “Focus debt.”

## Notifications

**Fact.** Apple calls notifications a channel for high-value interruptions.
Apple recommends avoiding duplicate notifications and routine use of Time Sensitive delivery.[^A6]

**Fact.** A controlled interruption study found slower completion, more errors, and more negative affect when peripheral tasks
interrupted active work.[^P1]

**Fact.** Another study found that breakpoint-scheduled notices reduced frustration and reaction time compared with
immediate notices.[^P3]

**Rule.** Keep macOS notifications off by default.
Ask for permission only after the user selects a notification option.

**Rule.** Never use Time Sensitive or Critical delivery for routine GitHub work.
Use Passive delivery or a user-set digest.

## Validation

Test these tasks with people who identify with ADHD:

1. Recover the last selected issue after a five-minute interruption.
2. Filter the global queue by organization, repository, state, label, and issue type.
3. Explain why each visible item remains.
4. Receive new data while a row has focus.
5. Complete the full flow with keyboard and VoiceOver.
6. Import a GitHub CLI account and explain its coverage.

Measure wrong selections, recovery time, filter comprehension, focus stability, and perceived interruption.
Do not measure medical outcomes.

## Evidence limits

Current evidence cannot prove that this app improves ADHD symptoms, productivity, or task completion.
It cannot prove that one filter density or refresh interval fits every user.
It cannot prove that a specific badge always helps or harms an ADHD user.

ADHD technology studies remain limited and often use small samples.
A 2022 review found that some ADHD technology research excluded people with ADHD from the construction of research goals.[^P7]

## Sources

[^A1]: Apple. **The menu bar.** Human Interface Guidelines. https://developer.apple.com/design/human-interface-guidelines/the-menu-bar

[^A2]: Apple. **Popovers.** Human Interface Guidelines. https://developer.apple.com/design/human-interface-guidelines/popovers

[^A4]: Apple. **Search fields**, **Lists and tables**, and **Outline views**. Human Interface Guidelines. https://developer.apple.com/design/human-interface-guidelines/search-fields

[^A6]: Apple. **Notifications** and **Managing notifications**. Human Interface Guidelines. https://developer.apple.com/design/human-interface-guidelines/notifications

[^A8]: Apple. **Keychain services.** https://developer.apple.com/documentation/security/keychain-services

[^W1]: W3C. **Making Content Usable for People with Cognitive and Learning Disabilities.** W3C Working Group Note. https://www.w3.org/TR/coga-usable/

[^W2]: W3C. **Web Content Accessibility Guidelines 2.2.** W3C Recommendation. https://www.w3.org/TR/WCAG22/

[^G1]: GitHub. **REST API endpoints for issues.** https://docs.github.com/en/rest/issues/issues

[^G2]: GitHub. **Filtering and searching issues and pull requests.** https://docs.github.com/en/issues/tracking-your-work-with-issues/using-issues/filtering-and-searching-issues-and-pull-requests

[^G3]: GitHub. **Managing issue types** and **Adding sub-issues**. https://docs.github.com/en/issues/tracking-your-work-with-issues/using-issues/

[^G4]: GitHub. **Managing personal access tokens.** https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/managing-your-personal-access-tokens

[^G5]: GitHub CLI. **gh auth token** and **gh auth login.** https://cli.github.com/manual/gh_auth_token

[^P1]: Bailey, B. P., and Konstan, J. A. 2006. **On the need for attention-aware systems.** Computers in Human Behavior. https://doi.org/10.1016/j.chb.2005.12.009

[^P3]: Iqbal, S. T., and Bailey, B. P. 2008. **Effects of intelligent notification management on users and their tasks.** CHI 2008. https://doi.org/10.1145/1357054.1357070

[^P5]: Bartoli, N., and Benedetto, S. 2022. **Driven by notifications: exploring the effects of badge notifications on user experience.** PLOS ONE. https://doi.org/10.1371/journal.pone.0270888

[^P7]: Spiel, K., Hornecker, E., Williams, R. M., and Good, J. 2022. **ADHD and Technology Research, Investigated by Neurodivergent Readers.** CHI 2022. https://doi.org/10.1145/3491102.3517592

