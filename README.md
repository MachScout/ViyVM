<img src="docs/images/icon.png" alt="" width="96" align="right">

# ViyVM

ViyVM runs macOS virtual machines on a Mac with Apple silicon, for automated testing and for AI agents.

- **Testing**, the first goal: faster and cheaper with AI. An agent tries an app in an isolated VM and writes down rules and UI tests; the
  tests then run without AI.
- **Agents.** Give an agent a VM of its own for a task, instead of your Mac.
- **CI/CD.** Run tests on several versions of macOS, on a Mac of your own.

It is a set of parts that work together: a Mac app, a command line tool (`viy`), an MCP server for agents (`viy mcp`), guest tools inside
macOS, and libraries for tests in Swift (`ViyTest`) and Python (`viytest`).

The name comes from Viy (pronounced “veey”), a creature from Ukrainian folklore that sees everything once its eyelids are lifted.

**What goes where.** `ViyVM.app`, `viy` and the MCP server are for your own Mac, a personal one too. The guest tools are only for the inside
of a VM: never install them on your Mac.

> [!IMPORTANT]
> **Set [rules](docs/guide/policy.md) before you connect an agent.** Without them the MCP server asks nobody: an agent can run commands as root
> in a VM, read and write files on your Mac with your rights, and type any account that is saved in ViyVM. The rules are no wall for an agent
> that also has a shell on this Mac, and no person has reviewed the security yet. [What is known](SECURITY.md)

ViyVM is in active development and may change a lot.

![The main window: VMs of four versions of macOS, one running with a slow network, one saved](docs/images/machines.png)

## What works now

- **[Images](docs/guide/images.md).** One command makes an image of macOS 13, 14, 15, 26 or 27 from Apple's installer, with a user, guest
  tools and settings for testing. Each task then gets a clone of it. A [registry](docs/guide/registry.md) of your own shares images between
  your Macs.
- **[Agents](docs/guide/agents.md).** 29 tools: windows and events, input, commands, files, recording. With Accessibility an agent also reads
  the elements of windows, clicks them by name and waits for changes instead of pausing. [Rules](docs/guide/policy.md) say what it may do, a
  [journal](docs/guide/journal.md) what it did, and [`viy usage`](docs/guide/usage.md) how much time and how many tokens that took.
- **UI tests without AI,** in [Swift](docs/guide/ui-tests.md) or [Python](docs/guide/python-tests.md). ViyVM can
  [write one](docs/guide/make-test.md) from what an agent did. [One command](docs/guide/test-runs.md) runs them on several versions of
  macOS, also on [other Macs](docs/guide/macs.md) of yours, and makes one report.
- **[Builds from Xcode](docs/guide/xcode.md).** One command builds a scheme on this Mac, runs it in a VM and tells its output, exit code, or
  crash with file and line. No breakpoints.
- **What tests need around them.** [Conditions](docs/guide/conditions.md) such as the language, the clock or a full disk;
  [what an installer changed](docs/guide/system-changes.md) in the system; [updates of an application](docs/guide/app-updates.md) from its old
  versions; a start from a [saved desktop](docs/guide/saved-start.md) in seconds.
- **[Updates of macOS](docs/guide/updates.md),** also to a developer beta, without an Apple Account.
- **[Passwords](docs/guide/accounts.md).** An agent or a test names an account. ViyVM types the login, password or one-time code from the
  Keychain and does not give out the value.
- **[A UDID that stays](docs/guide/images.md#hardware-model-and-udid-for-signing).** With the v1 hardware model you choose the ECID, and with
  it the provisioning UDID. Clones keep it, and an image with the same UDID can be built on another Mac, so one device in the profile covers
  them all.
- **[Network](docs/guide/network.md).** Slow, bad or no connection, your own DNS answers, blocked servers, a log, packets for Wireshark.
- **[Permissions](docs/guide/permissions.md).** Full Disk Access, Accessibility, system extensions and network filters with one command,
  through System Settings.
- **[Manual control](docs/guide/app.md).** Take over a VM at any time. Until you give control back, an agent can look, but its input is refused.

![The window of a VM: its screen, and the switch that gives you control](docs/images/vm.webp)

## Quick start

Needs a Mac with Apple silicon, macOS 15 or later (26 for network control) and about 70 GB free on an APFS disk. So far it was tested only
on a Mac with macOS 27. macOS runs at most two macOS VMs at a time.

1. Download `ViyVM-<version>.zip` from [Releases](https://github.com/MachScout/ViyVM/releases), unpack it and move `ViyVM.app` to
   `/Applications`. For the command `viy` in Terminal:

   ```bash
   sudo mkdir -p /usr/local/bin && sudo ln -sf /Applications/ViyVM.app/Contents/Helpers/viy /usr/local/bin/viy
   ```

2. Build an image. This downloads macOS from Apple and then takes 10 to 20 minutes. `--accessibility` lets the guest tools read and press
   the elements of windows; `--accept-license` says that you agree to Apple's license for macOS.

   ```bash
   viy image build sequoia --ipsw 15.6.1 --accessibility --accept-license
   ```

3. Start a clone of it:

   ```bash
   viy clone sequoia demo && viy start demo --wait --window
   ```

4. [Connect an agent](docs/guide/agents.md) or [write a test](docs/guide/ui-tests.md). If something does not work: `viy doctor`.

More: [Getting started](docs/guide/getting-started.md), [all documents](docs/README.md).

## Roadmap

Now ViyVM is an MVP that has to cover as much as possible, testing first. Work on security comes before version 1.0.

**Planned**

- More flexible control of the traffic of a VM, for testing the network part of apps.
- More flexible control of what agents may do and what not.
- More for agents without guest tools. Today they have the screen, mouse, keyboard, accounts, recording and network control there.
- A separate launcher for apps and code in the VM, so that they don't inherit the privacy permissions (TCC) of the guest tools.
- More in the guest tools. Whether they can be modular is not known yet.

**Most likely, later**

- Ready instructions for common work in Finder, System Settings and so on, such as updating macOS.
- A separate MCP server that controls the Mac itself through Accessibility, with more control over what AI may do.

**Maybe:** an Endpoint Security service in the guest tools, to see what happens in the system.

**Not planned:** Windows, Linux and other hosts.

## Contributing

I make ViyVM first of all for my own needs, but I think it can be useful to many others.

[Bug reports and feature requests](https://github.com/MachScout/ViyVM/issues) are welcome; I look at them as time allows. I don't accept
pull requests for now.

[MIT License](LICENSE) · [Third-party notices](THIRD_PARTY_NOTICES.txt)
