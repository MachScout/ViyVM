# Running a debug build from Xcode in a VM

Asked for by the owner: VirtualBuddy lets an agent run a debug scheme in a VM and wait for the run, ViyVM does not.

## What VirtualBuddy has

Read in its public repository on 2026-12-29. Three tools of its MCP server: `xcode_debug_status`, `ensure_xcode_debug_scheme` and
`wait_for_debug_run`. They do not build or run anything themselves. They write a personal scheme into the project, and Xcode, driven by a
person or by the MCP server of Xcode, runs it. The scheme starts a helper and a Python module in LLDB, by an experimental setting of Xcode
("Custom LLDB Commands"). The application goes to the VM, `debugserver` starts there, and its traffic goes over the virtual hardware.

What that needs: Apple's Command Line Tools or Xcode **inside the VM**, for `debugserver`; the experimental setting; a copy of the system
libraries of each macOS for the debugger; profiles that name the VM. Agents may do it only after the person has turned it on and named the
folders of the projects, because Xcode runs scripts of the project on the Mac.

## What ViyVM gets

One step that is useful without Xcode being open and without anything new in the VM: build here, run there, tell how it ended.

- `viy debug run <vm> <project> --scheme <name> [-- arguments]`, and the tool `vm_debug_run`.
- `viy debug wait <vm> <id>`, and the tool `vm_debug_wait`.

How it works:

1. Look at the VM: it runs, a user is logged in, the guest tools know commands in the background. What can't work is not built.
2. `xcodebuild -showBuildSettings -json` names the product of the scheme and the oldest macOS that it is for. One that the VM is too old
   for, and one that is not for macOS, is refused here.
3. `xcodebuild build`, configuration `Debug`, for this Mac, into a folder of ViyVM and not into that of Xcode, so that an open Xcode does
   not wait. The signature stays as the project makes it; `-allowProvisioningUpdates` is never given. `ENABLE_DEBUG_DYLIB=NO`: without
   it the code of a command line tool is in a second file beside it.
4. What still runs from the last run of the same product is ended, as Xcode does. The product goes to `~/viy-debug/<project>` in the VM
   by `vm.copy`.
5. The program itself, not `open`, starts in the background. `open` tells neither the exit code nor the signal. The request has a method of its
   own, `vm.exec_secret`: the runner writes down only names of variables and the number of arguments, and `vm.state`
   tells before whether the runner knows that. The shell before the program writes its process number into `~/viy-debug/.runs`.
6. Waiting is `vm.wait_for` for that command. After a code that may mean a crash the event `app.crashed` about that process number is
   awaited, the report is read from the VM, and `atos` on this Mac finds file and line of the crashed thread in the build. It is used only
   when the UUID of the build is the one in the report: after another build lines would be wrong.

The guest tools do not change. They give 128 and its number for a signal, which an exit code can be too. So only a report proves a crash, and
without one both are named. To tell them apart always, the guest tools would have to say it, and all images would need new ones.

Product, build and copy hold a lock on the folder of the project, because all schemes of a project are built there.

## Agents

Building runs scripts, plug-ins and macros of the project on this Mac with the rights of the person. No tool could do that before. The rule
`files` does not fit: an agent that may write in a folder could write a script there and have it run, and then nothing holds it to the
folder. So there is a new rule, `builds`.

Unlike all others it is `ask` when nothing was said, also in the preset `open`. Who has given agents all freedom in a VM has not said that
they may run programs on the Mac, and rules that were written before this version could not say anything about it. The answer "always" is
about one project; "until the machine stops" lies in the rules of the VM, and its runner takes it away. On a Mac that nobody looks at the
person says `viy policy <vm> --builds allow` first.

The rest goes through the runner as before: `files` for the product that is copied, `commands` for the start.

## Left out

- **A debugger**: breakpoints, looking at variables, Xcode's Run button. macOS comes without `debugserver`. It is a part of the Command Line
  Tools, which Apple gives out under a license that the user of that macOS accepts, so ViyVM neither puts it into images nor copies it from
  Xcode. In a VM where a person has installed them this can be built later; it needs a channel of its own between LLDB and the VM.
- **Registering the VM** with Apple and exchanging profiles. The UDID of a VM can be chosen already.
- **Tests of a scheme** (`xcodebuild test`), Swift packages without a project, tools that need libraries beside them.
