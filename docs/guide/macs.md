# VMs on other Macs

macOS runs two VMs at a time on one Mac. A second Mac of yours gives two more, and you use them from here as if they were on this one: from the
command line, by agents, and in tests.

```bash
viy macs add studio studio.local          # a name for it here, and what you give to ssh
viy macs                                  # which Macs there are, and whether they can be used now
viy list --mac studio
viy clone sequoia test-1 --mac studio
viy start test-1 --mac studio --wait
viy screenshot test-1 screen.png --mac studio
```

ViyVM opens no port and runs no service for this. It uses the `ssh` of macOS with your keys and your `~/.ssh/config`, and the `viy` that is
installed over there.

## Prepare the other Mac

1. **ViyVM of the same version** in Applications, and an image: build it there, or pull it there from a [registry](registry.md). If ViyVM is
   somewhere else, say where `viy` is: `viy macs add studio studio.local --viy /Volumes/Disk/ViyVM.app/Contents/Helpers/viy`.
2. **Remote Login**: System Settings > General > Sharing. Allow it only for your user.
3. **A key instead of a password.** `ssh-copy-id studio.local`, and then `ssh studio.local true` has to end without any question. ViyVM never
   asks for a password and never accepts an unknown Mac for you.
4. **Somebody logged in at its screen**, as the same user as in `ssh`. A locked screen is fine for a start, but a Mac that was started anew and waits
   at the login window can't run VMs. For a Mac without a person: System Settings > Users & Groups > Automatically log in as.
5. **No sleep**, or it can't be reached: System Settings > Energy.
6. **Only when its VMs are on an external disk:** macOS guards such a disk, from ViyVM and from `ssh` separately. Open ViyVM.app there once and
   allow it to read the disk. For `ssh`: System Settings > General > Sharing > Remote Login, the button (i), *Allow full disk access for remote
   users*. That opens everything on that Mac to whoever logs in there with `ssh`, so do it only on a Mac that is for tests.

`viy macs` then says `ready`, or what is missing. It tries over there what a start of a VM needs.

## Commands

`--mac studio` works with every command about VMs. With `VIY_MAC=studio` in the environment it is not needed, and all of them go there:

```bash
export VIY_MAC=studio
viy exec test-1 -- sw_vers
viy copy build/My.app test-1:/Applications/
viy record start test-1 film.mov
viy journal test-1
```

- Paths of files are of this Mac: in `copy`, `screenshot`, `record` and `net capture`. A film or a capture grows over there and comes here when it is
  stopped. The disks of `viy start --disk` are files of the other Mac.
- `viy show` opens the window of the VM on the screen of the other Mac.
- What belongs to one Mac works only there: `create`, `image`, `registry`, `config`, `credentials`, `policy`, `--first-boot-account`. With
  `VIY_MAC` set they are refused, so that you don't change this Mac by mistake.
- The first command takes a moment for `ssh` to log in. The connection then stays for ten minutes after its last use, for all commands and agents.

## Agents

The tools of [`viy mcp`](agents.md) take `studio/test-1` as the name of a VM, and `vm_list` shows the VMs and images of all Macs. A copy stays on the
Mac of its image: `vm_clone` from `studio/sequoia` makes `studio/test-1`. Nothing has to be set up over there for this, and a Mac that you add is known
at once; only the explanation for the agent comes with its next session.

**What an agent gets by a Mac that you add.** All VMs of your user on that Mac, not only its own: it can start, stop and delete them, run commands
in them, and type the accounts that are saved there. Its files travel through `vm_copy` as they do here. The tools give no command on the other
Mac itself. But an agent that has a shell on this Mac can run `ssh` with your keys as you can, with or without ViyVM. So add a Mac only when the
agent may use it, and best one that is only for tests.

**[Rules](policy.md) for its VMs.** What an agent does in a VM over there is judged there, by the rules of that VM. Making, starting, stopping and
deleting VMs there, and the files of this Mac, are judged here, by the rules that new VMs get on this Mac: `viy policy --new-vms`.

## Tests

`VIY_MAC=studio swift test` runs [tests with ViyTest](ui-tests.md) here, and their VMs over there. The image of the tests and the images that
`prepared` makes are on that Mac; applications and files are taken from this one. When the tests end or the connection is lost, their VMs switch
themselves off, and the next run deletes them. A VM that was kept after a failure goes on with `viy start <name> --mac studio`.
`VIY_MAC=studio pytest` does the same for [tests in Python](python-tests.md#on-another-mac).

Every machine boots there, also with [`start: .saved`](saved-start.md): ready desktops are not made on another Mac yet. The output says so.

[`viy test`](test-runs.md#several-macs-at-once) divides several versions of macOS among your Macs, and makes one report:

```bash
viy test UITests --macos 13,15,27 --macs here,studio
```

`here` means this Mac there, so no other Mac can have this name.

## What stays where

| | |
|---|---|
| Images, VMs, snapshots of their state | on their Mac |
| Accounts | on their Mac, in its Keychain. Only their names come here; `viy credentials set` has to be run there |
| Rules, journals | on the Mac of the VM; `viy journal --mac studio` reads them. The calls of an agent are also in its own journal here |
| The list of Macs | here, in the settings of ViyVM. Adding is not mutual |
| Files on their way | in a folder over there that only you can open, deleted right after the copy |

`viy macs remove studio` only forgets the Mac. Its VMs stay, and go on running.

## When it does not work

`viy macs` says for each Mac what is wrong. Every failure of this kind has the code `mac_unavailable`.

| It says | Do |
|---|---|
| … does not let you in without a password | `ssh-copy-id`; a key with a passphrase has to be in the agent: `ssh-add --apple-use-keychain` |
| ssh does not know … yet | `ssh studio.local` once by hand; compare the key and accept it |
| … shows another key than before | Find out why first. A new system on that Mac is a good reason |
| … is not reachable | It sleeps, is off, or is in another network |
| ViyVM on … has the version … | The same version on both |
| nobody logged in | Log in at its screen; see above |
| … does not open, or macOS does not let … read … | Allow it there, once: see above, *VMs are on an external disk* |
| The connection to … was lost | What was asked last may be done or not. The VMs go on. Look, and ask again |
| ssh did not forward the socket | The `sshd` over there forbids `AllowStreamLocalForwarding` |
