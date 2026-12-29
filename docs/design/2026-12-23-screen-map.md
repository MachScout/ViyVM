# Screen map, changes and recording

**Status:** written on 2026-12-23 from five points of the owner; the owner has not seen the decisions marked "mine" yet.

## What the owner asked for

1. Recording of the VM's screen, and screenshots, from the side of the Mac and not of the guest: to record a test run.
2. The list of windows is always in memory and is updated by events.
3. A map of what can be seen now: position, layer. Only visible windows; all of them by a separate request.
4. Deep contents only for the active window and for those that lie above everything (floating).
5. An API that returns only what has changed since the last time.

## Measurements behind the decisions (13.6, 5 applications)

| What | Time |
|---|---|
| List of windows from the window server in the guest | 0.2 ms |
| The whole of `vm.state` | 9 ms |
| `vm.state` while one application hangs | 262 ms |
| Elements of the active window | 10 ms |

The slow part is the titles, because each application has to be asked for them. So the memory of the guest holds **titles,
focus and applications**, and events update them. Positions and order are taken every time: that is 0.2 ms, and an answer
right after a click is never out of date (mine).

## Map

- Windows go from front to back. `visible` is the rectangle around the visible part, `share` is the share of the window that
  can be seen.
- What other windows cover is worked out from rectangles. Transparent windows as large as the screen (Dock, Notification
  Center) cover nothing; neither does a window with transparency. The login window does cover. Widgets on the desktop of
  macOS 27 are marked "on the desktop".
- `vm_state` gives only the windows of which something can be seen, and how many more there are. `all: true` gives all, also
  minimized and hidden ones.
- `vm_wait_for` still finds covered windows too.

## Contents

`vm_elements` without parameters gives the active window, and after it every window that lies above the ordinary ones: a
dialog of the system, a menu, a panel. Items of the menu bar and the Dock are not included; `menu_bar` and `screen` are for
them. Another window is read by its id.

## Changes

`vm_changes` compares the screen with what this client saw the last time:

- active application and focused window: before → now;
- windows: appeared, went away, moved, changed their title, were uncovered or covered by another one;
- elements: added, gone, changed (before → now). A new window gives all its contents, one that is gone gives one line;
- the first call only remembers, and gives the current state.

`wait` waits for the first change and until everything has settled. `vm_input` and `vm_element_action` with `changes: true`
answer with the changes at once. Without Accessibility only windows and applications are compared.

## Recording

The process of the VM takes frames from the same surface as the screenshots, so recording goes on with a hidden window too.
H.264 in `.mov`/`.mp4`, 30 frames per second. The film begins with the first frame, and the event `recording.started` comes
at the same moment. The file is written in parts: if the VM crashes, what was recorded stays.
Without a path the file goes to `<ViyVM folder>/recordings/`. An existing file is never overwritten. The default limit is
one hour. `vm_record`, `viy record start|stop`, a button in the window with the screen; the events `recording.started` and
`recording.stopped`.
