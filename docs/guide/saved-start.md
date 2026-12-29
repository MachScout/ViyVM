# Starting from a saved desktop

A machine with macOS 14 to 27 needs about half a minute from its start to a desktop that tests can use. From a saved desktop, with macOS
logged in and at rest, it goes on in 7 to 9 seconds, also from an external SSD. ViyVM makes an image that holds such a desktop, a *ready
image*, and every copy of it begins there.

## In tests

```swift
@Suite(.vm("sequoia", fresh: .eachTest, start: .saved)) struct MyApp { … }
```

The first run boots a copy of the image, waits until macOS is at rest, saves it, and keeps it as the image `ready-sequoia-…`. That takes
one to three minutes, once; it counts against the `.timeLimit` of the first test. All machines after that, also in later runs, go on from there.
So `fresh: .eachTest`, a new machine for every test, costs seconds.

- It works with `.prepared(…)`: the application is installed first, then the desktop is saved. If a test needs the application open,
  start it in the test.
- `network: true` and `conditions:` are a part of the saved desktop. Each combination has a ready image of its own.
- With `keepOnFailure: true` the failed machine is kept as usual. While you run it, tests boot, because it has the same identity as
  their machines.

### When it is made anew

By itself, when something it rests on has changed: the image or the prepared image, its settings, `network`, `conditions`, the version of
ViyVM, or the build of macOS on this Mac. The old one is deleted then. A ready image of tests is also deleted, at the next run with
`start: .saved`, when its image is gone or when it was not used for 14 days. `viy image list` shows them, and `viy image delete` removes
one at any time; the next run makes it again.

The same in Python: [tests in Python](python-tests.md#a-saved-desktop).

### When it can't go on

Then the machine boots, the test goes on, and the output says why in a line that begins with `ViyTest: booting instead of going on from a
saved desktop`. The reasons:

| Reason | What happens next |
|---|---|
| The screen of this Mac is locked: macOS goes on from a saved state only while it is unlocked | the next machine tries again |
| The guest tools say nothing for 30 seconds after the machine went on, which was seen in 2 of about 100 cases on macOS 13.6 | the next one tries again; after two in a row the ready image is made anew |
| Another copy runs, for example a failed machine that you look at | the next one tries again |
| macOS refuses the state | the ready image is thrown away, and the next machine makes a new one |
| There is no room for the state, or it can't be saved | all machines of this run boot |
| The machines are on [another Mac](macs.md#tests): there it is not possible yet | all machines of this run boot |

A Mac that runs tests must not lock its screen, or nothing is gained.

### What such machines have in common

They all begin in the same moment. Between two of them everything is the same that is the same in one Mac:

- the boot session, the time of the boot, the processes and their numbers, open files, what is in memory;
- the ECID, the serial number, the Hardware UUID and the network address. A server sees one Mac that comes again and again;
- maybe the next random numbers of programs that were already running. Programs that start afterwards got different ones in a check with five
  copies of macOS 27.3.1.

Files and settings of one test never reach another one. The clock jumps from the moment of saving to now when the machine goes on, so
timers and daily jobs of macOS that were due in between may run at the beginning. A test about the start of macOS, login items or launch
daemons needs `start: .boot`, which is what you get without `start:`. With a time among the `conditions` the clock begins at that time in
every machine.

## For people and agents

```bash
viy image ready sequoia
viy clone sequoia-ready work
viy start work --wait
```

- `viy image ready <image> [name]` makes `<image>-ready`, or the name you give. The same command after an update of ViyVM, of macOS or of
  the image makes it anew; when nothing has changed it says so and does nothing. Nobody deletes this image but you.
- `--net` makes one whose copies have [network control](network.md). It can't be added to a saved state later.
- **Only one copy can run at a time.** macOS goes on from a saved state only with the ECID and the network address it was saved with, so
  all copies have the same ones, and two of them in one network would disturb each other. ViyVM can't change that. The second copy is
  refused, and the error names the one that runs; `viy clone` says it already. Then either wait until that one is off, or let the
  second one boot: `viy start work2 --fresh`.
- `--fresh` forgets the state. When another copy runs, the VM also gets a network address of its own, and on the hardware model v2 an
  ECID of its own, so its UDID changes. On v1 the UDID stays.
- For VMs side by side from the beginning copy the ordinary image, or without the state: `viy clone sequoia-ready work --no-state`.
- An image that is not made anew may be refused after an update of macOS on this Mac.
- The state works only on this Mac. For several Macs [push](registry.md) the ordinary image, and make it ready on each of them.

## Room on the disk

The disk of a ready image is shared with the image it came from. The state takes as much as the memory in use: 1.9 GB for macOS 13.6,
2.7 GB for 27.3.1, and at most all the memory of the VM. When less than that is free, nothing is saved.
