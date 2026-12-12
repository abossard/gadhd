# Small manual

Follow the [quick start](../README.md#quick-start) to build and start GADHD.
You can keep personal ideas without connecting a provider.

## Open and connect

1. Click the GADHD icon in the menu bar.
2. Select the gear button to open **Settings**.
3. In **GitHub**, select **Use GitHub CLI account** if you have not connected.
4. In **Azure DevOps**, add the organizations that you use.

Use **General** to change appearance, text size, the defer schedule, or periodic refresh.
Periodic refresh stays off by default.
Press **Command-R** to refresh connected sources.

## Choose one item

| Choose | What happens |
|---|---|
| **ACT** | Start this item. GADHD pauses the previous active item and keeps it near the top. |
| **DEFER** | Hide this item until its return time. A human reply or remote status change can return it sooner. |
| **FORGET** | Hide this item until you restore it. Remote updates do not return it to the stream. |
| **DONE** | Finish the active item in your local list. |

These choices do not edit or close remote issues or pull requests.
GADHD counts each choice as equal progress, including **DEFER** and **FORGET**.
There are no overdue badges or red counters.

Active work stays first.
After a refresh, GADHD shows new human activity above older items.
Recent work stays near the top of the stream.
The first import does not mark old comments as new activity.

## Find work or add an idea

- Press **Command-F** to search cached work.
- Use **Filter** for organization, repository, label, state, and issue type.
- Use phrases, exclusions, or qualifiers such as `repo:`, `label:`, and `is:pr` in search.
- Enter `is:pr label:bug` to show pull requests with the `bug` label.
- Remove a filter chip to clear that choice.
- Press **Command-N** to add an idea. Use `#tags` and `@people` in its text.

Search changes only your local view.
It makes no remote request.
Pin up to three items in **Right Now**.
Select **Focus only** to hide the ordinary stream.
Select **Clear** to show it again.

## Change the view

| View | Use it to |
|---|---|
| **Stream** | See active work, new activity, pinned items, and the rest of your work. |
| **Deferred** | Find items that you set aside for later. |
| **Forgotten** | Select **Unforget** to return a hidden item to the stream. |
| **History** | See past choices and undo or redo them. |

Drag an edge or corner to resize the popover.
Select **Open in window** beside Settings to use a native window.
Close that window, then click the menu-bar icon to open the popover again.
Click the menu-bar icon to restore and focus an open native window.
Your draft and selected view stay unchanged.

## Keyboard reference

| Keys | Action |
|---|---|
| **Command-N** | Add an idea |
| **Command-F** | Search |
| **Command-R** | Refresh |
| **Command-,** | Open Settings |
| **Command-Z** / **Command-Shift-Z** | Undo / redo |
| **Up** / **Down** | Select an item |
| **Return** | Open the selected item |
| **A** / **D** / **F** / **P** | Act / defer / forget / pin |

The last three rows apply when the list has focus, not while you type.
You can undo or redo the last 100 actions.
While you edit text, **Command-Z** undoes typing instead of an item action.
