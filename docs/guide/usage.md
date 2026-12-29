# Usage

`viy usage` tells what a run of an agent cost, in time and in tokens, where that went, and whether another run was better. It reads the
[journal](journal.md), so nothing has to be switched on before.

```bash
viy usage                      # the last run
```

```bash
viy usage test-1               # the last run in this VM
```

```bash
viy usage --list               # all runs, the last one first
```

```bash
viy usage 2 1                  # the one before the last, and the last, side by side
```

```
Run mcp-6007  claude-code 2.1.0  ViyVM 0.1.0  2026-12-25 09:13:37 – 09:24:37
VM test-1  from sequoia-ax  macOS 15.6.1

Time              11 min 0 s          from the first call to the end of the last
  in tools        1 min 59 s   18 %
  waiting         2 min 13 s   20 %   asked for: wait, vm_wait_for, sleep
  between calls   6 min 48 s   62 %   the model and the person; at most 53 s, at 09:18:50

Calls  234 in about 63 requests to the model, 6 failed; clicks: 91 by element, 13 by coordinates
  vm_screenshot           90        2.3 s     45k tokens, 56 pictures
  vm_input                64   2 min 54 s     33k tokens, 6 failed
  …
```

## What a run is

One `viy mcp` lives as long as a conversation, and a conversation may do several tasks. It is cut where nothing was asked for 30 minutes, or
for 2 minutes when all VMs in use had been stopped or deleted. An agent that goes on with a new VM at once is still in the same run.

A run is named by its number in the list, by its name there, such as `mcp-4711:2`, or by a VM, which means the last run in it. The name of an
agent without a number, `mcp-4711`, means its whole conversation, however it is cut. The path of a journal means the same.

Numbers change with every new run, names do not. Journals are kept for 30 days.

## Time

- *In tools*: at least one tool was running. The wait of a click for its element is in it.
- *Waiting*: what the agent asked for, that is `wait` in `vm_input`, `vm_wait_for`, and `sleep` in a command.
- *Between calls*: nothing of ViyVM was running. The model was thinking, a person was reading or typing, or the agent used other tools. The
  journal can't tell these apart; the longest such time is shown, because a long one is often a person.

What was before the first call and after the last one is not in the journal.

## Tokens

The journal knows how many characters were asked and answered, and how large the pictures were. From that comes an estimate: two characters
for a token, 28 × 28 pixels of a picture for a token, and 120 tokens around each call. On runs of Claude Sonnet it was 4 % below the
[real numbers](../results/usage.md); other models may count in another way.

*Read again* is where most of the cost comes from. Everything that was asked and answered stays in the context, and the model reads it again
with each later request. So a large answer at the beginning costs more than the same one at the end, and ten calls in one request cost less
than ten requests. It is counted as if the context was never compacted; in a long conversation the real number is smaller.

The estimate has only the calls of ViyVM: no instructions, no thinking, no other tools. For all of it give the transcript of Claude Code:

```bash
viy usage --transcript ~/.claude/projects/<project>/<conversation>.jsonl
```

It adds the real tokens for each model: new ones, those read from the cache, those written; how large the context was, how often it was
compacted, and how long the agent waited for the person. Only numbers, times and the names of tools are read from the file, and nothing else of
it is shown or kept. What the compaction itself cost is not in the transcript. For two runs give one transcript that has both, or
`--transcript` twice, in the order of the runs.

There are no prices here: they change, and each kind of token has its own.

## Worth a look

| | |
|---|---|
| failed | Calls that ended with an error, by its code |
| the time ran out | Waits for something that did not come |
| pauses of a fixed time | `wait` with `ms`. `{"kind":"still"}` goes on as soon as the screen is at rest |
| commands with `sleep` | Counted once for a loop, and never longer than the command took |
| the state of a command was asked again | One `vm_wait_for` with `{"kind":"command"}` waits for the end instead |
| the same as the one before | Not wrong by itself: a button may have to be pressed twice |
| looks after which came only another look | Between the two nothing was done in the VM |

There is advice only where it is certain. Whether a look was needed only the agent knows.

This part needs the journal of the VM. If that is gone, the text says so.

## Two runs

The last column says how B differs from A, where it is a tenth or more. It does not say whether both did the same work: look at that first.
And two runs of the same task with the same version differ by themselves, so one of each proves little.

`--json` gives the same numbers for programs: one object, or a list of two.
