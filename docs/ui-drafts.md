# Menu-bar drafts

Gemini 4 Neon reviewed the parent-work layout against the anti-slop and accessibility rules.
All drafts use one primary action: open the selected item on GitHub.

## Draft A - nested tree

```text
Open items

v Feature: GitHub connection
    Handle a CLI reconnect
      acme/client #118
    Clear the token on sign out
      acme/client #121

v Feature: Organization policy
    Exclude an organization
      acme/client #94
```

This draft groups assigned issues under parent features.
It works when many issues share each parent.
It adds disclosure state and extra rows when one issue has one parent.

## Draft B - parent column

```text
Issue                               Parent
Handle a CLI reconnect              GitHub connection #102
Clear the token on sign out         GitHub connection #102
Exclude an organization             Organization policy #88
```

This draft keeps a flat order and gives the parent its own column.
It needs a wide popover and makes the eye move across two scan lanes.
Long parent titles truncate early.

## Draft C - inline parent context

```text
Handle a CLI reconnect
  -> GitHub connection #102  acme/client #118

Clear the token on sign out
  -> GitHub connection #102  acme/client #121

Fix popover focus
  acme/client #130
```

This draft keeps one narrow scan lane.
It shows the parent on a quiet second line.
It omits the parent line when no parent exists.
It does not collapse a feature group.

## Chosen draft

Stage 1 uses Draft C.
It fits a native menu-bar popover.
It keeps one keyboard action per row.
It also gives long parent titles more space.

## Applied visual system

The app uses solid native macOS surfaces with crisp 1 pt to 2 pt borders, plus optional Light and Dark comfort themes.
Typography starts at 16 pt for queue titles, 18 pt for focus cards, and 13.5 pt for metadata, with an in-app text-size control.
SF Symbols and soft accent colors mark issues, pull requests, parent context, and focus state.

The panel is 640 pt wide and 760 pt tall.
The top dock is closest to the menu bar icon, so it holds the most frequent controls: Undo, Redo, Idea, Refresh, and Settings.
A full-width switcher below it shows Stream, Deferred, Forgotten, and History.
The History view lists the last 100 steps, with the newest step at the top.
A click on a step moves the history to that step in one jump.

The popover places a bounded Right Now section (1 to 3 pinned items) above Up Next.
A Focus only toggle hides the backlog when pinned items exist.
Every task card shows its Act, Defer, and Forget buttons. No hover is needed.
Each button is at least 32 pt tall.

Issue numbers omit locale grouping separators.
Titles format matched backticks cleanly, and labels strip raw emoji shortcodes.
Search and filters live in one inline drawer without nested popovers.
Settings uses a compact content-sized window with native grouped forms.


