# Tokens and requests from the journal: how far the estimate is from the real numbers

Date: 2026-12-25. How to use it: [the guide](../guide/usage.md). The rule is in `Host/Sources/ViyCore/Usage/TokenEstimate.swift`.

No VM was started for this. The real numbers come from transcripts of Claude Code of earlier runs in ViyVM.

## The rule

For each request that called only ViyVM, the growth of the context until the next request is known. The tokens of thinking, which are told
separately, were taken off. The rest was compared with the characters of the arguments and answers and with the pictures.

| | Tokens |
|---|---|
| A character of arguments or answers | 0.5 |
| Around the arguments of a call | 75 |
| Around an answer | 45 |
| A picture | ⌈width / 28⌉ × ⌈height / 28⌉, as [documented](https://platform.claude.com/docs/en/build-with-claude/vision) |

A free fit gave 0.51 for characters of answers, 0.48 for arguments, and 1.1 for the pictures of 640×400, all of one size.

| Conversations | Model | Requests | Sum | One request, median | 90 % within |
|---|---|---|---|---|---|
| The two from which the rule was made | Sonnet 5.6 | 141 | −1.2 % | 2.4 % | 5.7 % |
| Seven others | Sonnet 5.6 | 571 | −3.6 % | 3.7 % | 8 % |
| | Opus 5.6 | 22 | −4.1 % | 3.0 % | 13 % |

22 requests are too few to say much about Opus. Agents of other makers were not compared.

## Requests

The journal does not know which calls the model sent together. Calls that follow each other within 1.5 s count as one request.

| Run | Counted | Real, with calls of ViyVM | Wrong places |
|---|---|---|---|
| 6 | 83 | 81 | 4 |
| 7 | 63 | 62 | 1 |

At 1 s it was 90 and 70, at 2 s 72 and 54. A model that answers much faster or slower needs another number. Both runs were with Sonnet at
high effort.

## The whole command

The two transcripts were turned into journals of the present form. `--transcript` gave the same tokens as counting them by hand: for run 7
66 requests, 4.12M read from the cache, 217k new, 71k written.

*Read again* was 4.3M for run 7, and 4.1M were read from the cache in all. That they are so close is chance: the first leaves out
instructions, thinking and other tools, and does not know that the context was compacted once.

## Not checked

- A journal written by a real agent of this version. `viy-e2e usage <image>` checks the numbers with calls whose cost is known.
- Pictures larger than 640×400: only the documented rule.
- A run with agents that Claude Code starts itself: only in unit tests.
