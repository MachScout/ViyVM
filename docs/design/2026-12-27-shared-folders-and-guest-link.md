# A list of folders that VMs may have, and a guest link that proves itself: design

Date: 2026-12-27. Status: approved by the owner on 2026-12-27 and changed the same day: one list of folders for all VMs instead of one for each, and a port that is open only for a moment. Extends the [first version](2026-12-23-first-version.md) and the [second round of the app](2026-12-24-app-settings-and-machines.md).

Marks: **[measured]** was seen on real VMs; **[decision]** means that the owner said so; **[proposal]** is the author's choice.

Two changes that don't depend on each other. Each can come in a version of its own.

## Why

- **Shared folders.** Which folders of this Mac a VM sees stands in its `viy.json`. The file travels with the VM. If a VM of somebody else is put among one's own, or a folder with such VMs is added or chosen, its start opens the folders that the other person wrote there.
- **The guest link.** The guest tools dial the runner and say which part they are, `root` or `session`. Nothing proves it. Another program in the VM can say the same and take the place of the real part: it gets the commands and files meant for that part, and it can say that a password field has the focus when there is none.

**Not in this design:** protection from a program that is already root in the VM; who may read the shared folders inside of the VM; rules for agents; the port for files, which has a token for each transfer already.

## 1. One list of folders that VMs may have

`shared-folders.json` next to `settings.json` in the support folder of the user, never in a folder with VMs:

```json
{ "folders": [ { "path": "/Users/me/Projects", "writable": true } ] }
```

- One list for all VMs, so that copies need nothing of their own. **[decision]** The first draft had an approval for each VM.
- `viy.json` still says which folders a VM gets. Before a start each of them has to be in the list or inside of a folder that is, with no more rights. Otherwise the VM does not start: `share_not_allowed`, with the folders and what to do. The check is in the runner, where the folders are opened, so it holds for the app, `viy`, MCP and tests.
- `viy set --share` and *Settings…* put the folder on the list too. `viy config shares` shows and changes it. The app asks at the start: *Share and Start*, *Start Without Them*, *Cancel*.
- An agent with a shell may change the list, since `viy` does not ask a person. **[decision]** for the first version.
- If the list can't be read, nothing is allowed.

What it does not do: a VM of somebody else gets a folder of the list without a question, if its `viy.json` names it by its path.

**Existing VMs** are not asked about. **[decision]** When there is no list yet, it is made once from the shared folders of the VMs in the known folders. A VM of somebody else that is there already is allowed with the others. A VM on a disk that is away at that moment is asked about when it is back. **[proposal]**

**The account of the VM** stays as it is. **[decision]** `viy.json` names the account whose password is typed for macOS in the VM, so a VM of somebody else can still name one of yours. `viy credentials` and the rule `accounts` are what limits it.

## 2. The runner dials the guest

Before, the guest dialed. This turns it around, because macOS itself then proves who answers.

**[measured]** on 13.6, 14.6.1, 26.6.2 and 27.3.1, one run each, with a small program in a VM:

| | User of the VM | root |
|---|---|---|
| Take a vsock port below 1024 | refused | works |
| Dial the host from such a port | – | fails, `EINVAL` |
| Be dialed by the host at such a port | – | works |
| Go on with a connection that root has accepted and passed on | works, reads and writes | – |

The refusal and the failing dial were the same on 15.6.1; the other two rows were not tried there at first. So nothing has to be kept secret, in the VM or on this Mac, and images need no secret of their own.

### How it goes

1. A part that has no link has the daemon listen at a free vsock port from 700 to 731. No program without root can.
2. It dials the runner as before, but only as a bell: "I am here, at this port". Anybody may ring; the only effect is that the runner dials.
3. The runner dials that port and says which part it wants. For `root` the daemon answers itself.
4. For `session` the daemon passes the connection to `ViyGuestTools.app`, as the reply to a message that the application has sent to its service. macOS checks the signature of the sender of each message: the team that signed the daemon, as for updates of the guest tools. In a build without a certificate it has to be exactly the installed application, which belongs to root. A local socket would not do: a program could open one, keep a copy, and become the application afterwards.
5. The port is closed again. From there on both links speak the present protocol. After a pause, a saved state or a broken link it begins again at 1.

**The daemon must not listen all the time.** Programs in the VM should find nobody at that port. A few milliseconds at each new link are left. The daemon also refuses connections that don't come from the host, since macOS 27 lets a program dial its own VM.

Commands still run in the daemon and never in the application, so Accessibility goes to nobody else.

| Other ways | Why not |
|---|---|
| A secret in a file of root | Every image and copy needs a new one, and the host has to learn it over the link that is in question |
| Dialing from a low port | macOS does not do it, see above |
| Check the signature from the host | The host sees only bytes, and a program can send anybody's |

### Older guest tools

- Older guest tools name no port. The runner goes on with the old link and marks it as unproven. `viy state` says so, with `viy tools update <vm>`.
- Everything works over an unproven link as before, also typing passwords. **[decision]** So the gap stays open in a VM until its guest tools are updated.
- Once a VM has had a proven link, `viy.json` remembers it, copies inherit it, and an old link is refused there. Otherwise a program could just pretend that the guest tools are old.
- Newer guest tools with an older ViyVM: the bell is a whole old link when the runner does not dial, so they still work.
- Older guest tools can't be put back into a VM that has had newer ones: this ViyVM no longer talks to them there.

What it does not do: before the first update a program in the VM can still pretend. A VM in which something bad may run already should be made anew from an updated image.

## Tests

- **Shares, without a VM:** a `viy.json` with a folder that is not in the list does not start; more rights than allowed; a folder inside, one with `..`; a copy; a folder of somebody else's VMs and another main folder; a list that can't be read; the first list made from the VMs that are there, only once; two programs that write the list at once.
- **Link, without a VM:** the runner against a made-up guest: a bell without a listener, two bells at once, a proven VM with only an old link, an unproven link on which everything still works.
- **Live, `viy-e2e link`, on 13.6 and the newest, before a release on all five:** a program of the user claims `root` and `session` before and after the real ones, and gets nothing. Then `tools`, `credentials`, `permissions`, `saved`, `ready`, `updates`, and a VM with older guest tools. Resuming needs an unlocked screen.

## Order

1. Shared folders. Only on this Mac, no new guest tools.
2. The link, in host and guest at once; then `refresh-tools` for the images.
