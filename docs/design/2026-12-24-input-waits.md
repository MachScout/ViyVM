# Waits instead of pauses in `vm_input`: design

Date: 2026-12-24. Extends the [design of the first version](2026-12-23-first-version.md). The decisions here are the agent's; the owner has not seen them yet.

## Why

Agents that test in a VM have to work faster and cheaper. The basis is three LuLu runs with Sonnet (52, 61 and 65 min).

## What the logs and the video showed

- Pauses cost time, not money. The agent puts a `wait` after 80% of the clicks "just in case": 1300 pauses, 32 min in three runs, 1.5 s on average.
- Frames of the video: after an action the last change on the screen comes within 0.23 s in half of the cases, and within 1.04 s in 90%. The changes themselves add up to 8 min of the 32.
- Half of the pauses come before a screenshot, half between the actions of one batch. They don't wait for anything in particular: `vm_wait_for` was used 6–9 times per run, mostly for the start of the VM.
- A screenshot is not a mistake of the agent. A 640×400 picture costs about 340 tokens, the list of a LuLu window 400–800 (up to 5000), and the screenshot is evidence at the same time. There is no problem of "a screenshot instead of elements".
- The cost comes from the number of requests to the model (252–313 per run, each of which reads more than 200,000 tokens again). A third of the clicks go to a new place, so a look is needed before them. The LuLu alert appeared in 9–13 different places in a run.
- `changes: true` was used 40 times, and in 25 cases there was a screenshot in the same response anyway. The answer is 1000–2000 characters, up to 12,000, against 200 without changes.

## Decisions

1. **`wait` with a condition.** `{"action":"wait","for":{…}}` takes the same conditions as `vm_wait_for`; `ms` is then the longest time to wait. If the condition does not come, the rest of the batch is not done, and the error says which action it was, what was done before it and what is on the screen.
2. **A new condition `still`** (also in `vm_wait_for` and `viy wait --still`): the screen has settled. The host works it out from the frames, so it works in every VM, also without Accessibility. If the screen goes on moving, the batch goes on, and the answer says so: a progress indicator is not an error.
3. **Click by element.** `{"action":"click","element":{"name":"Allow"}}`, also `move`. It waits until the element is there, enabled, not moving and not covered by anything, as in `ViyTest`. Several matches are an error with a list and the `ref` to choose one by.
4. **Descriptions and a hint.** The `instructions` advise the three things above. Advice alone is not enough: they advised `changes` too. So after the first two calls with long fixed pauses the answer itself says what to put in their place.

`changes` stays off. With a typical answer of 1500 characters and 200 calls, the context at the end would be 90,000 tokens larger, which makes a run about $1.5 more expensive, and there would be no fewer screenshots.

## `still`

A frame is scaled down to cells of 8×8 points. "Movement" is when more than 12 cells have changed, not counting the top 32 points (the clock). A text cursor and a small dot are smaller than that. The screen is still when there has been no movement for 0.5 s, or for 1 s if there was no movement yet.

The numbers were chosen from the video of the same 1304 pauses. Instead of 32.2 min it would come to 16.4. Before a screenshot: 0.87 s instead of 1.8. Within a second after the screenshot the screen was still changing in 17% of the cases, after fixed pauses in 25%, so pictures would not be taken too early more often. But in 13% of the cases something still appeared within the old pause: the button lit up, and the window came later. So before an action that needs a new window, wait for the window or click by element; `still` is for the look at the end. A more complex rule (different quiet times for small and large changes) gave nothing better.

## Click by element

- The fields `name`, `role`, `id`, `value`, `scope` mean the same as in the condition `element`; there is also `ref`. By default it searches in the focused window and above it.
- Name: first a match of the whole name, then of the whole text of a label, then of a part of the name, then of a part of the text. The first group that has anything decides. Parts count only after a second: otherwise "Allow" would press "Allow all" in the window behind, while the right button is still on its way. Windows and menus count only with `role`. If a button and its own label both match, they are the same thing.
- Elements without a place on the screen (items of closed menus) don't count.
- An element outside the visible part of a list is first scrolled into view through Accessibility.
- It waits 5 s; `ms` changes that.
- **Without Accessibility** there is the error `accessibility_not_granted` at once, with advice: `wait` for `text` returns the place of the text. It does not click blindly on recognized text: recognition mixes up letters and at times does not work at all.
- The click is made with the real mouse, not with `press`: what is tested is what a person does.

## What is left out on purpose

- A screenshot in the answer of `vm_input`: the agent asks for both in one response anyway, so there would be no fewer requests.
- An element in `type`: a click and `type` side by side give the same.
- Finding a check box by the label next to it. In LuLu 72 of the 78 check boxes have no name and no identifier, so only coordinates are left for them.

## Compatibility

Old calls work as before; the answer of `vm.input` gets an optional field. The guest part does not change, and images don't have to be updated. A VM started by an old `viy` does not know the new actions until its next start.

## Checks

Unit tests on a stub VM. Live on 27.3.1 and 13.6: `viy-e2e waits <image>`, a sequence in TextEdit and the errors (no such element, several matches, the screen does not stop moving). `scripts/measure-waits.py` does the same through `viy mcp` with pauses and with conditions, and counts the time, the calls and the characters.
