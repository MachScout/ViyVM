# Small texts on large screens, 2026-12-29

`viy wait --text "Enter Password"` found nothing in 25 seconds on the login window of macOS 27.3.1 at 2560×1664, two times of two, and took
0.1 s at 1280×800. The words are on the screenshot, 15 pixels high.

## Cause

`VNRecognizeTextRequest` makes every picture small before it looks for text. The whole screen took 0.20 to 0.34 s, gave three texts and no error.
A picture half as large, or up to twice as large, gave no more. So neither time nor stillness was the reason, and waiting longer could not help.

The same words in parts of the picture, each time with the words in 25 different places:

| Part | Found |
|---|---|
| 2560×160 | 0 of 25 |
| 1152×749 | 10 of 25 |
| 1280×208 | 14 of 25 |
| 1280×832 | 15 of 25 |
| 960×624 | 16 of 25 |
| 1024×1024 | 19 of 25 |
| 800×520 | 21 of 25 |
| 640×416, 640×640, 720×468, 720×720, 768×768 | 25 of 25 |

The longest side decides. At 1280×800 it was also partly luck.

## What is done now

The whole picture is read first, for large and long texts, and then parts of 720×720 that overlap, until everything that is waited for was found.
Lines that a cut went through are put together again. All parts of 2560×1664 take about one second.

| Login window at 2560×1664 | Before | After |
|---|---|---|
| macOS 14.6.1 | not measured | found after 2.0 and 1.7 s |
| macOS 27.3.1 | not found in 25.7 and 25.8 s | found after 2.1, 1.9 and 1.8 s |

At 1280×800 on 27.3.1 it takes 0.2 to 0.3 s.

After a logout with ⌘⇧Q the words are also pale, in a field that lets the picture behind it through. On 27.3.1 at 2560×1664 they were found
twelve times of twelve after 1.6 to 2.0 s, so contrast needed nothing of its own.

A text that is not there now costs about a second for each look instead of a quarter. Only one Mac was measured, with macOS 27.4.
