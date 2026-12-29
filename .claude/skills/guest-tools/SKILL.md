---
name: guest-tools
description: Change the guest tools of ViyVM (ViyGuestTools.app, viy-guest-daemon, ViyGuestCore, ViyProtocol) and bring the change into VMs and images. Use for any edit under Guest/ or Shared/, for new requests or events between host and guest, and when a VM has older guest tools than the host.
---

# Guest tools

`ViyGuestTools.app` runs in the session of the user and may have Accessibility. `viy-guest-daemon` runs as root: commands, files,
settings, updates, shutdown. Both call the host by themselves, which dials back; each has its own link.

## Rules

- They have to build and work on macOS 13. Newer calls go behind `#available`, private ones are loaded with `dlsym` and have a fallback.
- An answer never says more than what was read. What did not answer in time is told as such.
- Values of accounts never come here. Nothing here turns on secure event input.
- Commands and files belong to the daemon, not to the application: what the application starts would share its Accessibility.
- The bundle ID, the signature and the path `/Applications/ViyGuestTools.app` stay as they are. macOS binds the Accessibility permission
  to them, and the daemon refuses updates of another developer.

## A new request or event

1. Add its types to `Shared/Sources/ViyProtocol`. New fields are optional, so that a host and guest tools of different versions still
   understand each other.
2. Add a capability with a version, such as `files.v2`, when the host has to know whether the guest can do it.
3. The host asks for the capability first and says how to get it when it is missing: `viy tools update <vm>`.
4. Then the way outside: `viy`, MCP, `ViyTest`, the guide.

## Bring it into VMs

```bash
scripts/build.sh
```

```bash
build/viy tools update <vm>          # one running VM
```

```bash
build/viy-e2e refresh-tools <image>  # an image: updates a clone and puts it in place of the image
```

The Accessibility permission stays in both cases. Images made before the version that needs the change must be refreshed before live
checks: they test what is in the image.

## Check

`scripts/test.sh`, then the skill `live-checks`: at least `tools`, `elements`, `sight` on macOS 13 and on the newest one. Look also at a
VM whose guest tools are older than the host.

Logs in the VM: `/tmp/com.machscout.viyvm.guest-tools.log`, `/var/log/viy-guest-daemon.log`.
