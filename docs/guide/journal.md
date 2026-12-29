# Journal

ViyVM writes down what was done in its VMs, and by whom. It is there to look at after a run of an agent. [Tests](make-test.md) are made from
it, and [the numbers](usage.md) about time and tokens.

```bash
viy journal                      # all of them, the newest first
viy journal test-1               # the last run of this VM
viy journal test-1 --client mcp  # only what agents did
viy journal test-1 --follow      # watch
```

```
VM test-1  from sequoia  macOS 15.6.1  since 2026-12-25 18:54:03  …/journal/2026-12-25T185403Z-test-1.jsonl
18:54:41  mcp-4711  click Button "Save"; wait for still  0.9 s
18:54:43  mcp-4711  run ls ~/Desktop  0.1 s
18:54:50  person  control.taken
```

- There is one journal for each run of a VM, from its start to its end, with everything that agents, `viy`, tests and ViyVM.app asked
  for, how long it took and what went wrong. Questions that programs ask all the time, such as the state, are left out; of tests only what
  they did and waited for is kept.
- There is another one for each agent, that is for each `viy mcp`, with every call of a tool and the size of the answers.
- For clicks, texts and waits of agents it also keeps which element they went to, with its name and the title of its window.
- Decisions by the [rules](policy.md) are there as `policy`, changes of the rules as `policy.rules`. What was decided before a VM ran is in the
  journal of the agent.
- `viy journal --mac studio` reads the journals of [another Mac](macs.md): they stay where the VM is.
- `mcp-…` is an agent, `cli-…` the command line, `test-…` a test, `person` somebody at the window or in ViyVM.app. An agent that runs `viy`
  in a shell of this Mac looks like the command line.
- Values of accounts are never in it, nor are the arguments and variables of [builds from Xcode](xcode.md). Everything else that was typed
  or run is, also a password that somebody typed as ordinary text, and the beginning of the answers. Only you can read the files.
- They are in the folder `journal` next to the images, one JSON object in a line, and stay when the VM is deleted: for 30 days, and not more
  than 200 MB in all.
