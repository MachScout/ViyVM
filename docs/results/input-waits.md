# Waits instead of pauses in `vm_input`: results

Date: 2026-12-24. Host: macOS 27.4, M1 Pro. Guests: 27.3.1 (model v1) and 13.6. Design: [../design/2026-12-24-input-waits.md](../design/2026-12-24-input-waits.md). How to use it: [the guide](../guide/agents.md).

## What the logs showed

Three LuLu runs with Sonnet: 52, 61 and 65 min, 252, 281 and 313 requests to the model, $8.97, $10.97 and $12.58.

| | Run 1 | Run 2 | Run 3 |
|---|---|---|---|
| `wait` pauses | 384 | 501 | 497 |
| of these, right after a click | 304 | 344 | 407 |
| `vm_wait_for` | 6 | 9 | 7 |
| Clicks: on a known place / on a new one | 234 / 114 | 252 / 125 | 303 / 147 |
| `sleep` in `vm_exec`, calls | 18 | 54 | 77 |

- 1304 pauses were compared with the video: 32.2 min in total. The last change on the screen after an action comes within 0.23 s in half of the cases, within 1.04 s in 90%, within 2.49 s in 99%. The changes themselves take 8.1 min.
- Screenshots were not the wrong choice. A 640×400 picture costs about 340 tokens, the list of the elements of a window often more, and a screenshot is evidence as well.
- The money goes into the number of requests, not into the pauses. Pauses cost time.
- `changes: true` was used 40 times, and in 25 of them there was a screenshot beside it anyway. So it stays off by default.
- 72 of the 78 checkboxes in LuLu have neither a name nor an identifier. They can't be clicked by element, only coordinates are left.

## Measurement

`scripts/measure-waits.py`: open TextEdit, type a text, an item of the "Format" menu, "File → Save…", a name, "Save", a screenshot. Everything goes through `viy mcp`, without a model. The first round (warm-up) does not count, then 5 rounds each. The file was checked every time.

- **look**: as in the logs: a click, 1.5 s, a screenshot, the next click. The script finds the places itself, and this time is subtracted.
- **blind**: all places are known beforehand, one batch, 1.5 s after each click.
- **wait**: one batch with clicks by element and with conditions.

| Guest | Way | Time, median (from–to) | Calls | Screenshots | Characters of requests and answers | Correct |
|---|---|---|---|---|---|---|
| 27.3.1 | look | 21.3 s (21.3–21.4) | 15 | 7 | 3969 | 5 of 5 |
| | blind | 14.7 s (14.6–14.9) | 3 | 1 | 2571 | 5 of 5 |
| | wait | **7.1 s** (6.4–7.3) | **3** | 1 | 3583 | 5 of 5 |
| 13.6 | look | 21.4 s (21.2–21.5) | 15 | 7 | 3903 | 5 of 5 |
| | blind | 14.7 s (14.5–14.8) | 3 | 1 | 2504 | 5 of 5 |
| | wait | **6.0 s** (6.0–6.4) | **3** | 1 | 3430 | 5 of 5 |

An earlier run, made before the fix for a part of a name, gave the same: 21.2 / 14.7 / 7.1 s on 27.3.1 and 21.3 / 14.7 / 6.0 s on 13.6, also 5 of 5.

How to read this:

- 15 calls against 3 is the best case: every button has a name. In LuLu the gain will be smaller.
- An agent can ask for a click and a screenshot in one answer, so "look" is about 8 requests to the model, not 15.
- For the same 1304 pauses the rule of `still` would by calculation give 16.4 min instead of 32.2, which is about 5 min less for a run of an hour. This is a calculation from the video, not a measurement.
- The descriptions of the tools grew from 22.9 to 28.0 thousand characters. They go into every request, but that is less than 1% of the context of those runs.
- **Whether agents really make use of this is not measured.** That needs a paid run.

## Checked

| | Result |
|---|---|
| `scripts/test.sh` | all passed: Shared 23, Guest 57, Host 288 |
| `viy-e2e waits`, 27.3.1 and 13.6 with Accessibility, 3 rounds each | passed; rounds of 8.5, 7.3, 7.2 s and 7.2, 6.0, 5.9 s |
| `viy-e2e waits ventura-13.6-tools`, without Accessibility | the conditions `still`, window and application work, a click by element is refused at once |
| `viy-e2e textedit macos-27.3.1-v1-tools-ax 3`, the old calls | passed |
| `ViyTest` examples (TextEdit) on 27.3.1 | 3 of 3 |

The checks without Accessibility and of `textedit` were made before the last two changes: waiting for the whole name, and the text of the hint.

What failed on the way:

- The scenario failed twice through its own fault: a terminal that did not move, which `still` correctly called still, and a TextEdit dialog that does not exist for plain text.
- At first the name "Save" could click "Save All" if the right button had not appeared yet. Now a part of a name counts only after a second.
- During the work the external disk disappeared from the system for a minute, and the test VM was lost. The checks were then repeated from a new copy.

## Limits

- `still` does not see changes smaller than a word or two, nor the top 32 points. A still screen does not mean that the work is done: when a window has to appear, wait for the window.
- While a batch is waiting, other input to the same VM stays in the queue, as during an ordinary pause.
- If an application did not give all of its elements, the only match may not be the only one. The answer always says what exactly was clicked.
- The guest tools have not changed, so images need no update. A VM started by an older `viy` does not know the new actions until its next start.

## Not checked

- An agent with a model; LuLu; browsers.
- `still` live with the fallback source of screenshots and on a Retina screen.
- A person taking control in the middle of a wait: only by a unit test.

## A click on a menu that was lost

`waits` failed once on 15.6.1: after a click on *File* there was no *Save…*. The same chain was then repeated in one VM with emptied caches,
and the click on *File* right after a choice in *Format* opened nothing twice in 14 rounds. The events tell why: in the good rounds *File*
opened 2 to 3 milliseconds after *Format* had closed. So the click had come while the application was still busy with the menu before, and
had waited for its end; now and then it was lost there.

Since then a click on an item of a menu ends when the menu has closed: when the application tells it, or 0.3 seconds after the window of the
menu has gone, for the panels of the system tell nothing. A unit test fails without that. The same 14 rounds with it: all right, *File* opened
0.32 to 0.38 seconds after *Format* had closed, and a round took 10.4 s instead of 9.9 s. ViyTest clicked items of menus by their place and
now does it the same way.
