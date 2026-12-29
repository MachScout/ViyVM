# What changed in the system

A mark remembers how the system of a VM is. Later ViyVM compares: what did the installer put where, which services did it add, and
what did the removal forget?

```bash
viy system mark demo
```

```bash
viy system changes demo
```

```
388 changes since the mark "default", made 4 min ago
files:
  + /Applications/MyApp.app (folder, 344 files, 81.2 MB)
  + /Library/LaunchDaemons/com.example.MyApp.helper.plist (1.0 KB)
  ~ /private/etc/hosts: size 213 → 240
launch daemons:
  + com.example.MyApp.helper: as root, starts /Library/PrivilegedHelperTools/com.example.MyApp.helper
Unknown: permissions: macOS lets only programs with Full Disk Access read them (authorization denied)
```

`+` came, `-` went, `~` is different. Files that belong together are one line; the number above counts each of them. To see each of them:

```bash
viy system changes demo --inside /Applications/MyApp.app
```

`--all` lists every file, and `--json` gives a program everything. With `--name` a VM has several marks, and `--since` says which one
to compare with; `viy system marks demo` lists them. A mark of the same name is replaced; of more than 20 the oldest go.

**To check a removal**, compare with the mark from before the installation. What is left is told as added.

Do the removal on the screen of the VM when it deletes users. macOS asks a person before that ("… would like to administer your computer"), and
nobody can be asked for what `viy exec --root` starts, an installer package too: `dscl` ends with `eDSPermissionError`, and the user stays.

## What is compared

| What | Where from |
|---|---|
| Files | `/Applications`, `/Library`, `/usr/local`, `/opt`, `/etc`, cron, `/Users/Shared` and `~/Applications` with everything in them |
| Names only | folders of applications in `~/Library`, logs, caches, hidden files in the home folder, the top of the disk |
| Services | launch daemons and agents: files, whether they are loaded or switched off, also those that an application brings itself |
| Background items | what System Settings shows under Login Items & Extensions |
| Extensions | system extensions, kernel extensions, network filters, VPN and DNS settings of applications |
| Packages | receipts of installers |
| People | users, groups and their members |
| Trust | certificates in the System keychain and which of them are trusted; names and hashes only |
| Permissions | what applications were allowed in Privacy & Security, if it can be read (see below) |
| Rules | configuration profiles, rights of `authorizationdb` |
| Network | services with DNS and proxies, the firewall, rules of `pf`, programs that listen on a port |
| Protection | SIP, Gatekeeper and the like |

Small files in the folders for services, settings and `/etc` are compared by what is in them: written again with the same text is no
change. Others are compared by size, time, mode and owner.

## What is not

- What macOS does by itself: its databases, statistics, updates of its protection, whatever is called `com.apple.…`, and ports that
  its own services open for a while.
- `~/Desktop`, `~/Documents` and `~/Downloads`: macOS would ask the user whether the guest tools may look there.
- `/tmp` and `/private/var/folders`, `/private/var/db`, other disks, and the system volume, which is sealed.
- The user's own keychain, extended attributes, and extensions of applications such as widgets or share menus.

Passwords, contents of profiles and other private things are never read into a mark. A mark says that a file is different, not what
is in it.

## Unknown is not "nothing"

What could not be read is told as unknown, with the reason, and never as "no change". Permissions are the usual case: macOS shows
their database only to programs with Full Disk Access, which the guest tools have only after
`viy grant <vm> full_disk_access guest-tools`.

## Restarts and copies

Marks are files in the VM, which only root can read. They stay after a restart, and a copy has the marks of the VM or image it was
made from. So one mark in an image serves all of its copies:

```bash
viy system mark my-image-vm --name clean
```

The answer says when the VM was started again since the mark, when macOS was updated, and when the mark comes from the VM that this one
is a copy of. A system extension that waits for a restart to go is told until then. The list of agents belongs to who is at the screen:
with another user there it is unknown.

## Agents

The tool `vm_system_changes` does the same: `action` `mark` before, `changes` after, and `inside` for the files in one folder. It shows
at most 25 lines of each kind.

## Tests

```swift
let clean = try await vm.markSystem()
// … the test goes through the installer
try await vm.expectSystem(since: clean,
    .added(.files, "/Applications/MyApp.app"), .added(.daemons, "com.example.MyApp.helper"), .added(.packages, "com.example.MyApp"),
    nothingElse: true, allowing: [.any(.files, "/Library/Logs/MyApp")])

// … and through the removal
try await vm.expectNothingLeft(since: clean, except: [.any(.files, "/Library/Logs/MyApp")])
```

- `.added`, `.removed`, `.changed` and `.any` take the kind and the name as `viy system changes` shows it. `*` stands for anything, and
  a folder means what is in it too.
- Both wait up to 30 seconds, for macOS finishes some of the work of an installer a little later. `within:` changes that.
- A failure lists what is missing, what is there instead, and what nobody expected.
- With `nothingElse`, and in `expectNothingLeft`, an area that is unknown fails the test, except for permissions. `unknown:` changes
  which ones may be.
- `vm.systemChanges(since: clean)` gives all changes, for conditions of your own: `changes[.ports].isEmpty`.

The same in Python: [tests in Python](python-tests.md#changes-in-the-system).

## Good to know

- A mark takes a few seconds, longer with very many files. More than three minutes is not waited for: the folders that were not reached
  are unknown.
