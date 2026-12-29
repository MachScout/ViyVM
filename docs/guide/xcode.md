# Running a build of Xcode in a VM

One command builds a scheme of your Xcode project on this Mac, runs the product in a VM, and tells how it ended: output, exit code, or the
crash with file and line.

```bash
viy debug run demo ~/Projects/My --scheme My
```

```
viy: c1-k7mq crashed with SIGTRAP after 3.6 s
viy: EXC_BREAKPOINT (SIGTRAP): Fatal error: Index out of range / Trace/BPT trap: 5
viy: report in the VM: /Users/admin/Library/Logs/DiagnosticReports/My-2026-12-29-141502.ips
viy: thread that crashed (com.apple.main-thread):
viy:   0  libswiftCore.dylib  _assertionFailure(_:_:file:line:flags:) + 176
viy:   3  My  total(_:) (/Users/you/Projects/My/My/Order.swift:12)
```

This Mac needs Xcode, the VM needs only the [guest tools](guest-tools.md) and a user who is logged in. Sources stay on this Mac.

- The project is a `.xcodeproj`, a `.xcworkspace`, or the folder with one. The scheme has to make an application or a command line tool for
  macOS. The configuration is `Debug`; `--configuration` takes another one.
- Arguments for the program come after `--`, variables with `--env NAME=value`. Those that begin with `DYLD_` do not arrive.
- `viy` ends with the exit code of the program, with 128 and the number of the signal after a crash, and with 124 when `--timeout` ended it.
  `--timeout` takes 1 to 86400 seconds.
- What still runs in the VM from the last run of the same product of this project is ended first. The copy stays in `~/viy-debug` there, in
  a folder for each project.
- When the build fails, the errors are shown, and the last line says where the whole output is.
- One project is built by one run at a time. A second one, also of another scheme, waits until the product of the first is in its VM.

In a script or beside other work:

```bash
viy debug run demo ~/Projects/My --scheme My --background
```

```bash
viy debug wait demo c1-k7mq --timeout 300
```

`wait` ends with 3 while the program still runs. The id is that of a command in the background: `viy exec demo --id c1-k7mq` shows the output so
far, with `--stop` it ends the program, and `viy wait demo --command c1-k7mq --text ready` waits for a text in the output. The program stays
in the VM when you press Ctrl-C.

With `--mac` the build is made here and runs in a VM on [another Mac](macs.md) of yours.

## Crashes

macOS takes up to a minute to write its report about a crash, and ViyVM waits for it. Files and lines come from the build on this Mac. After
you have built again they would be wrong, so then only the names that macOS knows are shown. A report counts only when it is about the
process of this run: the one about the run before may come late.

A code above 128 has two meanings. The guest tools give 134 when `SIGABRT` ended the program, and a program may also end with 134 by itself. ViyVM
says that it crashed only when there is a report, and otherwise tells the code and which signal it may mean. After a code that may mean a crash
it waits up to 90 seconds for a report.

## Agents

`vm_debug_run` and `vm_debug_wait` do the same. A build runs scripts, plug-ins and macros of the project **on this Mac, with your rights**, not
in the VM. So you are asked before the first one, also when you have set no [rules](policy.md). *Always* is about this one project, whatever
is in it by then. On a Mac that nobody looks at, allow it before:

```bash
viy policy demo --builds allow
```

A VM that an agent makes gets this only when the rules for new VMs allow it too: `viy policy --new-vms --builds allow`. *Until the machine
stops* is not offered for a VM on another Mac, because this Mac does not see when it stops. The rule `files` counts for the finished
product, which lies in the folder `xcode` in `~/Library/Application Support/ViyVM`.

Arguments and variables may hold secrets. [Journals](journal.md), questions and tests that are [made from the journal](make-test.md) have only the
names of the variables and the number of arguments. What the program prints is in the journal, as with every command: its beginning.

## Signing

The product keeps the signature that the project gives it. ViyVM never signs again, and never lets Xcode ask Apple for profiles. *Sign to Run
Locally* works in every VM. An application with a provisioning profile needs the VM in it: see
[UDID for signing](images.md#hardware-model-and-udid-for-signing).

## What it does not do

- **No breakpoints, no variables, no Run button of Xcode.** A debugger needs Apple's `debugserver` in the VM. macOS does not have it; it comes
  with the Command Line Tools, under a license that ViyVM can't accept for you, and ViyVM has no connection between Xcode and the VM for it
  yet. In a VM where you have installed the Command Line Tools yourself, `lldb` works there in Terminal.
- The program starts by itself and not through Finder or `open`. macOS may then ask for permissions, such as reading the Desktop, in the name
  of the guest tools, and not of your application. To see these questions as a user sees them, start it with
  `viy exec demo -- /usr/bin/open <path>`; then its output and exit code are not known.
- Libraries that lie beside the product and not inside of it are not copied.
- Tests of a scheme and Swift packages without a project don't work here. For UI tests see [ViyTest](ui-tests.md).

The first build takes as long as a clean build in Xcode, because it has a folder of its own; the next ones are as fast as there. Delete the
folder `xcode` when you need the space.
