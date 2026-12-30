# Changelog

Versions follow [Semantic Versioning](https://semver.org). Before 1.0 anything may change between minor versions.

## 0.1.1 — 2026-12-30

Update if you built images or machines with 0.1.0: it wrote the password of the VM's user into a file on your Mac. The rest comes from using
ViyVM in earnest for testing.

- **Passwords in journals:** 0.1.0 wrote the password of a VM's user into the journal whenever it typed it itself, in `viy image build` and
  `viy create --auto`. Now such values are marked and never written down, whatever their length, and errors and the log of a build don't
  have them either. Journals of builds with 0.1.0 still have the password for up to 30 days. To be rid of it, delete the files with `-build-` in
  their name in the folder `journal`, and change the password if you use it elsewhere.

### Highlights

- **[macOS Recovery](docs/guide/command-line.md#macos-recovery)** with `viy start --recovery`, and **[pausing](docs/guide/command-line.md#pausing)**
  with `viy pause` and `viy resume`.
- **[Builds from Xcode](docs/guide/xcode.md)** in a VM, with their output, exit code, and crash with file and line.
- **[Accounts](docs/guide/accounts.md#where-an-account-may-go)** that go only to the applications and sites that you name, and with Touch ID each
  time if you like.
- **[Imports](docs/guide/images.md#importing-a-vm)** from Tart and VirtualBuddy leave the original as it was, keep the hardware and can install
  the guest tools.
- **For scripts:** [the address of a VM](docs/guide/network.md#the-address-of-a-vm) and
  [a folder for one run](docs/guide/command-line.md#a-folder-for-one-run).
- **Typing** follows the keyboard layout of the VM, and [macOS can be told to leave typed text alone](docs/guide/conditions.md#corrections-of-typed-text).

### Changes

- The documents say clearly what goes where: the application, `viy` and the MCP server on your own Mac, a personal one too, once
  [rules](docs/guide/policy.md) are set; the guest tools only into a VM. The advice in the notes of 0.1.0 not to connect agents on a
  personal Mac no longer holds. The installer of the guest tools refuses to work outside a virtual machine.
- **`viy debug run` and `viy debug wait`** build a scheme of an Xcode project on this Mac, run it in a VM and tell its output, exit code, or
  crash with file and line. Agents have `vm_debug_run` and `vm_debug_wait`, 29 tools in all. No breakpoints: see
  [Builds from Xcode](docs/guide/xcode.md).
- **A rule `builds` for agents.** A build runs scripts of the project on this Mac, so you are asked before the first one of each project, also
  without any rules. [Rules](docs/guide/policy.md)
- A password goes into a field that was named also when Safari on macOS 13 gave it the focus without protecting its input: `viy` leaves the
  field and enters it again. Before, it refused about once in five times. Without that protection it still types nothing.
- A click on "Allow" never presses "Don’t Allow" where no button is called just "Allow", as in a question about a folder on macOS 13. The error
  lists the buttons that are there.
- The clock of a VM stays right after several short pauses in a row. macOS added them up and put it back by all of them, seen on 27.3.1.
  Needs the new guest tools.
- `viy copy` of `~/Documents`, `~/Desktop` and other folders that macOS lets nobody delete works, and leaves no hidden folder behind. The copy
  can be moved and deleted.
- `viy ip <vm> [--wait <seconds>]` prints the IP address of a VM, and `viy state` and `vm_state` tell it too, with `--json` as `ip`. An address
  that nobody knows for certain is not shown. [The address of a VM](docs/guide/network.md#the-address-of-a-vm)
- `viy start <vm> --share <name>:<folder>[:rw]` gives a VM a folder of the Mac for one run, without a change of its settings or of the list of
  folders that VMs may have. [A folder for one run](docs/guide/command-line.md#a-folder-for-one-run)
- `viy set --share` and `viy config shares add` refuse a folder that is not there also when its path goes up with `..`. Before, `/tmp/none/../..`
  was taken for the whole disk of the Mac.
- An account can be kept to applications and web sites: `viy credentials set <account> --app … --site …`, also in *Passwords*. Elsewhere it is
  refused with `wrong_place`. Accounts without it go everywhere, as before. [Where an account may go](docs/guide/accounts.md#where-an-account-may-go)
- `--confirm` asks for Touch ID or the password of this Mac each time that an account is typed, also by a program with a shell.
- Letting an account go to more places than before asks for Touch ID or the password of this Mac, also with `viy credentials import`.
- Building an image refuses an account that is kept to applications or sites, or that you confirm each time.
- `--visible-field <field>` allows one field, such as a code, in ordinary text fields without opening them for the password.
- With `--accounts ask` the field is checked before you are asked, and again after your answer. The question names the field, the application
  and the site, and *always* holds only there. Earlier answers for accounts named no place and are asked again.
- Typing no longer ends as `interrupted` when an application does not say for a moment where the focus is.
- `viy credentials list` and *Passwords* show which images and VMs use an account. Deleting a VM or an image says what happens to its
  account, and `viy credentials remove` refuses to remove one that is in use without `--force`.
- The reminder of a password that is not saved comes once for each image, not for every copy or start, and never with `--json`.
- `viy start --recovery`, and `recovery` of `vm_start`, start a VM into macOS Recovery. [macOS Recovery](docs/guide/command-line.md#macos-recovery)
- `viy pause` and `viy resume`, the tool `vm_pause` and *Pause* in the application hold a VM where it is and let it go on, with the clock put
  right. [Pausing](docs/guide/command-line.md#pausing)
- `viy stop` answers the question that Setup Assistant asks about a shutdown, and asks again when macOS was still starting and did not hear it.
  Before, it gave up after 45 seconds. [Shutting down](docs/guide/command-line.md#shutting-down)
- **Import from VirtualBuddy keeps the hardware:** CPUs, memory, and the size of the screen with Retina. A disk that is not raw is refused with
  the way to convert it.
- **`viy image import --install-tools`** installs the guest tools in the imported image, with `--accessibility` also their permission. Without
  it the steps for doing it by hand are printed. [Importing a VM](docs/guide/images.md#importing-a-vm)
- **The user of a new machine without a file:** `--credentials <account>`, or `--account -` for standard input. A file that others can read gives
  a warning. [The user](docs/guide/images.md#the-user)
- **A build can be followed:** `viy create` and `viy image build` say at the beginning how, there is a log of the build, and `viy list` shows the
  step. Commands that ask for a VM that is still being made say so, with the name that it has until then.
- `viy image import` leaves no `lock` in the folder of the original, works with a folder that can only be read, and refuses a VM that runs in
  Tart or VirtualBuddy, that is only suspended, or of which nobody can tell.
- `viy list` and `viy image list` tell whether there are guest tools, `installed` or `unknown`, also as `tools` in JSON, and `viy start --wait`
  says before the waiting when none have ever answered.
- The state of an image is `ready` in `viy list` too; it was `-`.
- Giving up a build removes its account only when ViyVM made it and nobody has changed it.
- When a copy of a saved VM can't start because another one runs, the error names it and says why. `viy start --fresh` now boots such a copy
  beside the others, with a network address of its own.
- `viy wait --text`, `vm_wait_for` and the tests find small texts on large screens, such as *Enter Password* on the login window at 2560×1664.
  The text recognition of macOS makes a large picture small first, so the screen is now read in parts too. When the screen could not be read
  at all, the answer says so instead of "not there".
- `viy state` and `vm_state` say when nobody is logged in, and when that is not known; in JSON `loggedIn`.
- `type` and shortcuts follow the keyboard layout that is active in the VM, and refuse what it does not have with its name. Passwords and
  logins too. This needs the guest tools of this version; without them the keys are those of the US layout, as before.
- `viy conditions <vm> --no-text-corrections`, also in `vm_conditions`, `ViyTest` and `viytest`: macOS leaves typed text as it is, without
  capital letters, spelling, quotes and dashes of its own. [Why and how](docs/guide/conditions.md#corrections-of-typed-text)
- `viy grant <vm> full_disk_access guest-tools` lets the commands of `viy exec` and copies read and change what macOS guards: Desktop, data of other
  applications, the database of permissions, `systemsetup`. No questions and no *Data Access Blocked* then. [Guest tools](docs/guide/guest-tools.md#files-that-macos-guards)
- A command or copy that waits for a question of macOS is ended after some seconds, and the answer has the question and what to do. When macOS
  refuses something without a question, a hint says so. `Ran` of `ViyTest` and `viytest` has both, as `asked` and `hint`.
- `viy grant` works for Safari, which lies in two places for macOS and is one application.
- The help of `viy grant` and `vm_permission` said that applications have to be in `/Applications`. They don't: Terminal works too.

### Notes

- Update the guest tools of your images and VMs too, with `viy tools update <vm>`: the keyboard layout, the text corrections, the questions of
  macOS that hold up a command, and the clock after several pauses need those of this version. With those of 0.1.0 the rest works as before.
- With rules for agents, answers *always* for accounts are asked again, because the earlier ones named no place.
- Not tried on real things: Touch ID itself, a bundle written by VirtualBuddy (a rebuilt one was used), and the refusal of a VM that runs in
  Tart (only a stand-in for its lock).
- The number of characters of a password can be seen as dots on a screenshot. macOS shows notices about the guest tools in the background, and
  they can't be hidden completely.
- Known: in checks `ViyGuestTools` once stayed without a link for more than 20 seconds after it had been ended by force, on two VMs. The cause
  is not known; it has not come again in 21 runs.
- Known: right after its first start in a new VM Safari may give no answer for a second or two. `viy act` and `vm_element_action` with a ref then end
  with "The application does not answer" and have done nothing: ask again, or name the element in `viy act` or in a click of `vm_input`, which
  wait by themselves.
- Known: on macOS 13.6 `viy system changes` may show `/private/var/root/Library/Preferences/memoryanalyticsd.plist`, which macOS makes by itself.
- Of the known problems of 0.1.0 those with a saved VM of macOS 13.6 and with a picture that stands still remain.

## 0.1.0 — 2026-12-28

The first version.

### Highlights

- **Images** of macOS 13, 14, 15, 26 and 27, built from Apple's installers without any manual step, and shared between Macs with a registry of
  your own. [Images](docs/guide/images.md), [registry](docs/guide/registry.md)
- **Agents** see and control a VM with the 26 tools of `viy mcp`, by elements and not only by pictures. You set rules for what they may do,
  and a journal tells what was done. [Agents](docs/guide/agents.md), [rules](docs/guide/policy.md), [journal](docs/guide/journal.md),
  [time and tokens](docs/guide/usage.md)
- **UI tests without AI,** in [Swift](docs/guide/ui-tests.md) and [Python](docs/guide/python-tests.md), or
  [written by ViyVM](docs/guide/make-test.md) from what an agent did. [`viy test`](docs/guide/test-runs.md) runs them on several versions of
  macOS and makes one report.
- **What tests need around them:** language, clock and other [conditions](docs/guide/conditions.md),
  [what an installer changed](docs/guide/system-changes.md), [updates of applications](docs/guide/app-updates.md), a start from a
  [saved desktop](docs/guide/saved-start.md).
- **[Updates of macOS](docs/guide/updates.md)** in a VM, also to a developer beta without an Apple Account.
- **[Accounts](docs/guide/accounts.md):** passwords are typed by the host and never shown to the agent, also in a VM without guest tools if you allow it.
- **[Network](docs/guide/network.md):** slow, bad or no network, own DNS answers, blocked servers, a log and packet capture.
- **[Permissions](docs/guide/permissions.md)** of macOS for applications with one command, through System Settings.
- **[A UDID](docs/guide/images.md#hardware-model-and-udid-for-signing)** for provisioning that can be chosen and stays the same in all copies.
- **[VMs on other Macs](docs/guide/macs.md)** of yours, over SSH.
- **[ViyVM.app](docs/guide/app.md)** with the screens of the VMs, images, passwords, rules and settings, in English and Ukrainian.
- **`viy doctor`** looks whether this Mac is ready and says what to do.

### Notes

- Needs a Mac with Apple silicon and macOS 15 or later; network control needs macOS 26. Tested only on one Mac with macOS 27.4 (M1 Pro).
  VMs on another Mac were tried with a stand-in for SSH, and a registry only on the same Mac, without HTTPS.
- No person has reviewed the security yet. Don't connect agents to it on a personal Mac. The rules for agents are no wall.
  [What is known](SECURITY.md)
- Known: on macOS 13.6 the guest tools now and then (2 or 3 of 100 times) stay silent after a saved VM goes on. `viy stop --force` and a new
  start help. A saved VM can't go on while the screen of the Mac is locked.
- Known: now and then no new picture of the screen comes although macOS in the VM goes on. ViyVM tells it and keeps what may show the cause.
  [Guide](docs/guide/command-line.md#when-the-picture-stands-still)
- Known: each `viy image push` gives the image a new digest, also when nothing in it is different. Other Macs then need
  `viy image pull --replace`.
