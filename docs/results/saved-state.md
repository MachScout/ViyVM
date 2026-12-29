# Saved state and copy options: results

Date: 2026-12-23. Host: macOS 27.4, M1 Pro. Model for the behavior: "Save & Close" in VirtualBuddy.

## How it works

- `viy save <vm>`, the item *Save State and Stop* in ViyVM.app and in the menu of the window, `vm_stop` with `save: true` for agents. The memory and the devices go into `state.vzvmsave` in the folder of the VM, and then the VM switches off.
- The next `viy start` goes on from that place. The file is removed before the guest runs again: it fits only the disk as it was at that very moment. If the VM could not be resumed and the guest has not run, the file comes back.
- A copy and an image take the state with them. Such a copy keeps the ECID and the MAC, otherwise macOS refuses ("invalid argument"). So it can't run at the same time as the original: `identity_in_use`.
- `viy start --fresh` forgets the state; `viy clone --no-state` and `viy image make --no-state` copy without it.
- After a pause the guest's clock is behind (13.6 does not catch up by itself), so the host sets it through `viy-guest-daemon` (`clock.set`).

## Checks

| Check | 13.6 | 27.3.1 (model v1) |
|---|---|---|
| Saving | 5.8–6.0 s, a file of 1.9 GB | 6.4–11.9 s, a file of 2.7 GB |
| From `start` to ready | 4.9–5.3 s | 6.0–8.0 s (an ordinary start takes 28–33 s) |
| Unsaved text in TextEdit, the same `kern.bootsessionuuid`, HTTPS, the clock off by 2.5 s at most | yes | yes |
| A copy next to the original | refused | refused |
| An additional disk | refused, the state stays | the same |
| The copy goes on from its own moment, `--fresh` boots | yes | yes |
| `viy-e2e saved` on the `-tools` and `-tools-ax` images | passed | passed |

`viy-e2e saved <image>` repeats all of this.

## Network and guest tools after resuming (2026-12-25)

Found by live runs on five systems: `saved` failed on 14.6.1, `network` on 13.6.

**An address that no longer exists.** The Mac gives addresses to the networks of its VMs when they come up: while a VM with network control is running, it holds 192.168.64.x, and the ordinary network gets 192.168.65.x. If this has changed between saving and resuming, the guest asks for its old address, there is no answer, and it takes a new one only after about 11 s. Now `guest_ready` after resuming comes when the guest's router answers, after 15 s at the latest. VMs with the rule "offline" or with 100% loss don't wait for the network. `viy-e2e address <image>` changes the addresses on purpose; it needs both places for VMs.

**Guest tools on 13.6 that fell silent for good.** After resuming they sometimes did not answer until the VM was switched off by force. With the code before the fix there were 3 cases in about 70 resumes (0 of 14 and 1 of 34 with network control, 1 of 14 without it, and the one that led us to this). What can be seen from inside the VM: the connection to the host breaks while the state is being saved, the guest tools dial again, and `connect` does not return from the guest's kernel. `netstat -an` hangs at that time too. Now `viy` itself closes the connection before it pauses the VM. **This is not enough.** On 2026-12-25 there were 100 resumes on 13.6, 50 without network control and 50 with it: 99 succeeded (from `start` to the answer of the guest tools 3.7–10.7 s, in two cases 15.5 and 22.4 s), and once, with network control, the guest tools fell silent again. The difference from 3 in 70 may be chance (one-sided Fisher's exact test, p = 0.19). An assumption that has not been checked: `viy` closes only established connections, and guest tools that are just dialing meet the pause in the middle of `connect`. In these attempts the VM was saved about a second after it had been resumed, when such a call is most likely. A VM that has fallen silent can only be switched off with `viy stop --force`; what was not saved in it is lost. The unit test checks only that both connections are closed and that the guest can dial again.

Since then such a VM was looked at from inside, and the assumption above looks wrong: see [below](#guest-tools-that-fall-silent-on-136-seen-from-inside).

**The scenarios after the fixes** (2026-12-25, 12:02–12:22): `address`, `network` and `saved` passed on all five systems, 15 of 15; the times are in the table in [images.md](images.md). `address` changed the guest's address each time, and the network answered at the latest 0.5 s after the VM was ready.

## Limits

- **While the screen of the Mac is locked, a VM can't be resumed**: macOS answers "permission denied". Saving is still possible, and the file stays. Found on 2026-12-23: after the screen was locked at 20:02:40, a check at 20:03 still passed, but from 20:28 onwards both 13.6 and 27 were refused, models v1 and v2, and also with an old build of the programs with which everything had worked. At 20:48 the screen was unlocked, and the same files, saved while it was locked (13.6 on v1, 27 on v2), were resumed.
- If the Mac has given its VMs other addresses in the meantime, the VM is ready about 10 s later (see above).
- On 13.6 the guest tools occasionally (once in 100 resumes) stay silent until the VM is switched off by force (see above).
- When both places for VMs are taken, resuming gives `vm_limit`, and the state stays.
- The file works only on this Mac and may stop fitting after an update of macOS. Then only `--fresh` is left.
- The file takes as much space as the memory in use, up to all the memory of the VM.
- A VM with an additional disk can't be saved.

## Guest tools that fall silent on 13.6, seen from inside

The fault described above came again in the first run of `saved` on 13.6: a copy of a saved VM went on, and its
guest tools never answered. This time the VM was kept and looked at with its mouse and keyboard:

- `viy-guest-daemon` and `ViyGuestTools` were in the state `U`: they wait in the kernel and can't be ended. `netstat -an -f vsock` hung
  too. The rest of the system worked.
- The logs of both end with `host closed the link` in the same millisecond, about 3 seconds after they had connected. `viy` pauses the VM
  some 60 ms after that, and the guest tools dial again after 500 ms. So most likely both dialed at the same moment, half a second after
  the VM went on, and it was not the pause that met them, as was assumed before.
- Not tried yet: whether two programs that dial at once can hang the kernel of 13.6 without any pause. If they can, they have to dial one
  after the other.
