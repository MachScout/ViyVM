# What an agent sees in a VM: results

Date: 2026-12-24. Host: macOS 27.4, M1 Pro. Guests: 27.3.1 (model v1) and 13.6. The guest tools have changed: images need `viy-e2e refresh-tools`, and until that is done a single VM needs `viy tools update <vm>`.

## What changed

| | Before | Now |
|---|---|---|
| Recording right after the start | `vm_record start` refused as long as there was no picture | Accepted at once, the answer takes 2 s at most. The film begins with the first picture, and that is when `recording.started` comes. If there never was a picture, `stop` says so |
| Modal windows (layers 8 and 101) | Without title, identifier and focus | They have all of these and can be waited for by title with `wait_for`. Icons of the menu bar are still not queried |
| Applications without an icon in the Dock | Did not count as running | Count unless they belong to macOS: `vm_state`, `wait_for` with `app` and `gone`, and in ViyTest `launch`, `expect(.running)`, `kill` |
| Open menus | Only in `front` | Also in `screen`. Closed submenus are not read |
| Equal names | `Cancel` and `cancel` were ambiguous | The exact spelling wins. The error says in which window each match is: `in w95 LuLu "LuLu Alert"` |
| An element scrolled out of sight | Refused, unless it can do `scroll_to_visible` itself | The guest scrolls what is around it: with the scroll bar, page by page, with the wheel. After each step it checks whether the element has moved |
| Checkboxes, switches, lists and fields without a name | Only coordinates | The line has `label "…"`, and a click by this text finds them, but only after everything that fits by name. First `AXTitleUIElement`, otherwise the text on the same line. Where it is unclear, there is no label |
| Crashes of applications | Not visible | The event `app.crashed`: the application, the cause and the path of the report. Reports older than the start of the guest tools cause no event |

The rules for choosing an element are now in `ViyCore/ElementTarget.swift`, shared by the click and the command line. `placed: false` also finds the items of a closed menu.

A review of the code led to seven more fixes:

- The exact spelling wins only among whole names. For the part "all", "Select All" and "Install" remain equal matches.
- A click by a `ref` outside the list that was read looks for the element in `screen`, and for a menu item in `menu_bar` too. Before, the element was read alone, without the window around it, and the click could hit what lies over it. If its surroundings are not found, there is an error. The exception is icons of the menu bar.
- Scrolling has 3 s of real time, including the answers of the application. If that was not enough, the error is `timeout`, and the next request goes on from the same place. The click after the scrolling has one more second.
- Only one request scrolls an area at a time, the second one waits. Scrolling in a `Popover` does not touch the window under it.
- If a list put something else into the same row during the scrolling, the answer is `staleRef`.
- A folder of reports that could not be read for a moment does not turn old crashes into new ones.
- `launch` by path in ViyTest recognizes the application by its identifier, not by the beginning of its name.

These seven were checked only by unit tests: the live runs below were made before them.

## Text for the README

> **Recording from the first picture.** `vm_record start` may be called right after `vm_start`, also with `wait: false`. The film begins with the first picture of the VM; the event `recording.started` tells when that was.
>
> **Applications of the menu bar** (no Dock icon) are told and waited for like others, unless they are a part of macOS.
>
> **Controls without a name** are shown with `label "…"`, the text that belongs to them, and are clicked by it: `{"action":"click","element":{"name":"Allow DNS"}}`. A name always wins over a label. Where it is unclear whose text it is, there is no label.
>
> **Out of sight in a scroll area?** Click by element all the same: it is scrolled into view first.
>
> **Crashes** come as the event `app.crashed` with the cause and the path of the report in the guest.
>
> `viy-e2e sight <image>` checks all of this on a VM; the image has to end in `-ax`, and `Examples/build-probe.sh` has to be run before.

## Checked

`viy-e2e sight` on real VMs: 13.6 and 27.3.1, one complete run on each, both passed. The menu bar application `Examples/Probe` is started with `--menu-bar` and says itself what was pressed in it.

| | 13.6 | 27.3.1 |
|---|---|---|
| Recording accepted before the first picture | in 2.2 s | in 2.2 s |
| `recording.started` after the request | 15.3 s | 16.2 s |
| Applications in `vm_state` | Finder, Probe | Finder, Probe |
| `Cancel` / `cancel`, a checkbox by the text beside it | yes | yes |
| Scrolling to rows 25, 40 and back to 2, AppKit and SwiftUI | yes | yes |
| The menu of the icon and the "File" menu in `screen`, closed submenus not read | 19 items, 0.2 s | 22 items, 0.5 s |
| A panel on layer 8: title and focus; two windows above layer 100 with the same button | yes | yes |
| `vm_state`, median of 20 and longest | 14.7 and 23.4 ms | 9.0 and 10.6 ms |
| `app.crashed` after "Crash" was pressed | 14.5 s | 43.1 s |

The Mac was busy with other work during these runs, so the times prove nothing. On 27.3.1 almost all the time until `app.crashed` was macOS itself writing the report: the file name says 22:12:34, the event came at 22:12:35.

Unit tests: Shared 30 and Host 303 passed. Of the 71 in Guest, `answersRequestsWhileOneIsSlow` fails under load. It checks an order by time, and this work did not touch it; on its own it passes.

What the live run found:

- On macOS 13 Accessibility shows an `NSSwitch` as a `Button` with a number, not as a `CheckBox`. It had no label; now it has one.

### Where a click by element goes (2026-12-25)

Found with the LuLu tests, where this caused most of the 25 failures of the first full run.

- **Checkboxes and radio buttons with a text.** The frame of the radio button `Once` in a LuLu alert is 214×18, but the circle with its text takes only the left 55 px. AppKit accepts a click only there, while `viy` clicked the middle of the frame, and nothing happened. Now the click goes to the box or the circle itself. Checked with `viy-e2e sight` on 14.6.1, 15.6.1, 26.6.2 and 27.3.1: a click in the middle of the frame does nothing on any of them, a click by element works on all.
- **A sheet larger than its window.** `viy` considered a button below the lower edge of the window invisible, because it cropped the sheet to the frame of the window. Now a sheet counts as a separate window. Checked with the profile wizard of LuLu (27.3.1).

### Table rows, long menus, values in errors (2026-12-25)

Three faults that an agent ran into while testing LuLu. The guest tools have not changed, so images need no update.

| | Before | Now |
|---|---|---|
| Equal buttons in the rows of a table | Only by number or coordinates | `row`: a text in the same row. `{"name":"list","row":"curl"}`, `--row curl`, in ViyTest `window.row("curl").button("list")`. The whole text wins over a part. `row` alone means the row |
| A menu item beyond the edge of the screen | "Point 832.0, -45.0 is outside the 1280×800 screen" | The click turns the wheel over the menu until the item can be seen |
| The error `element_not_found` | An element without a name was listed without its value | With the value: `PopUpButton #view = "All Rules"`. If there is no such row, it lists the rows; if the row is there but the element is not in it, it lists what is in the row. Of several equal elements each is named with its row |

How a menu follows the wheel was measured on Probe with 60 items. On 14 and later one pixel of the wheel moves the menu by a whole item (22 px, from 26 on 24 px). On 13.6 it takes 10 pixels, less does nothing. So the first step depends on the version, and each next one is calculated from how far the menu has moved. The frame of a menu in Accessibility is its visible part, while the frames of the items are correct beyond it too. At an edge where the menu goes on there is an arrow as high as an item: what is under it also counts as out of sight.

Limits:

- The guest sees only the rows that are on the screen now. A long table has to be scrolled or filtered first, and the error says so.
- If the menu does not react to the wheel (eight steps in vain), the click goes where the item says it is, and if that is outside the screen, there is an error.

Checked with `viy-e2e sight` on all five systems. Probe with `--menu-bar` has an AppKit table with 24 rows and the same button `list` in each, a SwiftUI list with `Open` buttons, and a menu with 60 items, which is higher than the screen. The application says itself what was pressed in it.

| | 13.6 | 14.6.1 | 15.6.1 | 26.6.2 | 27.3.1 |
|---|---|---|---|---|---|
| `list` in the rows `curl` and `curl-b`, `Open` in the row `Kyiv` | yes | yes | yes | yes | yes |
| Click on item 3 (above the screen), s | 2.5 | 1.6 | 1.6 | 1.8 | 2.3 |
| on item 55 (below) | 2.5 | 1.6 | 1.3 | 1.8 | 2.0 |
| on item 30 (nearby) | 2.1 | 1.4 | 1.3 | 1.7 | 1.7 |

The real menu where this was found is the rules filter of LuLu on 27.3.1. The test `Rules.views` now switches it by click eight times ([lulu.md](lulu.md)). The library `ViyTest` on 13.6: 12 of 12 examples.

An agent with a model has not tried these changes yet.

## Limits

- The label is guessed from the place on the screen. A checkbox more than 14 points away from the text to its right gets no label.
- The event `app.crashed` comes when macOS has finished writing the report, sometimes only after 40 s. When an application is expected to crash, first wait for `app` with `gone`.

## Not checked

- The real LuLu and the sheet of System Settings on macOS 27: their trees are only in unit tests.
- A label from `AXTitleUIElement`, and a recording without any picture at all: only by unit tests.
- Reports from `/Library/Logs/DiagnosticReports`: both live crashes were in the user's folder.
- An agent with a model.
