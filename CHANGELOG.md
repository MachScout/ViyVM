# Changelog

Versions follow [Semantic Versioning](https://semver.org). Before 1.0 anything may change between minor versions.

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
