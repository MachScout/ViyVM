# Screen map, changes and recording: results

Date: 2026-12-23. Host: macOS 27.4, M1 Pro. Design: `docs/design/2026-12-23-screen-map.md`.

## Speed (Ventura 13.6 with Accessibility, 5 applications, median of 40 requests)

| Request | Before | Now |
|---|---|---|
| State with the map of the windows | 8.7 ms | 5.7 ms |
| The same while an application in the background hangs | 262 ms | 5.5 ms |
| The same while the active application hangs | not measured | 5.5 ms, the longest 266 ms |
| Changes since the last time | — | 14 ms |
| State during a recording | — | 5.8 ms |

Recording at 30 frames per second: about 15% of one core. Size: from 0.1 MB/s on a quiet screen to 0.35 MB/s during work.

## What `viy-e2e screen <image>` checks

A new window, typed text, an opened and a closed menu can be seen in the changes; a covered window disappears from the map
but is among all windows; a minimized one is marked; a system dialog is read without a separate request; a hung Safari slows
nobody down, and the title of its window is known; the film has the right length, and its last frame matches the screen.

## Findings

- The list of windows costs 0.2 ms in the guest; it is the titles that are slow. So the titles and the focus are kept in
  memory, and the positions are read each time.
- The Dock has a transparent window over the whole screen. If it counted as opaque, the map would be empty.
- On macOS 27 the window of a menu begins above the top edge of the screen, so a menu has to be looked for in the middle of
  its visible part.
- A film whose first frame comes after its clock has started sometimes can't be opened at that place. The clock now starts
  with the first frame.
- Without Accessibility the changes show only windows and applications. What has changed inside a window can be seen in a
  screenshot.
- Cmd+A in a save panel that has just opened sometimes arrives later than the first typed letters: `report2` became `port2`.
  Without a pause this happened 1 time in 80, with a pause of 150 ms 0 times in 80. The runner itself now waits 150 ms between
  a shortcut with Cmd and text.
- The mouse pointer can be seen in the film.

## Everything checked again

The `-tools` and `-tools-ax` images of both systems have the new guest tools.

| Scenarios | 13.6 | 27.3.1 |
|---|---|---|
| `screen`, `tools`, `credentials` (with AX and without), `elements`, `input`, `work`, `window` | passed | passed |
| `textedit` | 3 of 3, then 25 of 25 and 5 of 5 | **1 failure in the third round**, then 30 of 30 and 5 of 5 |
| Claude Code through MCP, the task with TextEdit | 3 of 3 | not run |

The failure of `textedit` on 27: the file did not appear within 8 s. It could not be reproduced, neither with the old guest
tools nor with the new ones (30 rounds each). The likely cause is the same race after Cmd+A, but the name of the file was not
recorded at that time, so this is not proven. Now the scenario records it.
After the pause was added, `credentials`, `input` and `textedit` were repeated; `window` on 13.6, `screen` on 27.
