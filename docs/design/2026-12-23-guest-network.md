# Network of the guest: design

Date: 2026-12-23. Approved by the owner. Extends the [design of the first version](2026-12-23-first-version.md), item 3 of "Not in the first version".

## Why

To check how an application behaves with a slow, bad or missing network, to see where it connects to, and to replace the answers of DNS. The same way for a person, a script and an agent.

## Decisions of the owner

- Network control is **a separate option that is switched on**. Without it the VM has the ordinary network, as before.
- DNS that is not encrypted is analyzed, blocked and replaced.
- The contents of HTTPS are not needed for now.

## Approaches

| Approach | For | Against |
|---|---|---|
| **A. A relay on the host (chosen)** | The guest is not changed; the channel of the agent goes over vsock, so it works without a network too | Host with macOS 26+ (not checked on 15) |
| B. `dnctl` and `pf` in the guest | Ready tools of Apple | Root in the guest, changes the system that is being tested |
| C. A proxy with a certificate of our own | The contents of HTTPS can be seen | Breaks applications that pin their certificate; the rest of the traffic can't be seen. Can be added later |

The path of a packet: guest → `VZFileHandleNetworkDeviceAttachment` → the process `viy run` → `vmnet` (shared mode) → internet. A trial on 2026-12-23: root is not needed, `com.apple.security.virtualization` is enough; 56 MB/s against 60.

## What there is

**Switching it on:** `viy start <vm> --net`, `vm_start` with `net: true`, "Start with Network Control" in ViyVM.app. Without this the network commands give `network_control_off`. A saved VM goes on with what it had when it was saved.

**Log.** Connections: name or address, port, protocol, amount of data, time, state, application. DNS: name, type, answer, time, whether a rule changed it. The name of a server is taken from DNS and from the beginning of TLS or HTTP. The application is named by `viy-guest-daemon`; if it was too late or is old, the application is unknown. The log keeps the last 5000 entries of each kind and is not written to the disk.

**Rules** can be changed while the VM runs, hold until it is switched off, and don't get into copies:

- delay (ms each way), loss (%), speed down and up (kbit/s), "offline"; presets `3g`, `edge`, `bad-wifi`, `slow`;
- blocking of a server: a name, `*.name`, an address or a subnet, optionally a port; silence or a refusal;
- DNS for a name or `*.name`: "no such name", "refused", silence, other addresses; a delay and a loss of its own;
- `force-plain-dns`, off by default: closes port 853, the known DoH servers and the automatic switch to encryption.

**Recording** all packets into a `.pcap` file happens only on request, because the file holds their contents.

**Waits:** `vm_wait_for` with the kind `connection` or `lookup` and the field `host`.

## Rules of accuracy

- One address may belong to several servers. If only some of its names are blocked, the decision waits for the name in TLS or HTTP; UDP 443 is closed then, so that the application goes over to TCP.
- Where the name is not known, the address is shown, not a guess.
- A question for the HTTPS record (type 65) of a replaced name gets an empty answer, otherwise the application would learn the real address from there.

## Limits

- Encrypted DNS can't be seen; DoH on an unknown server can't be stopped. ECH hides the name.
- For HTTPS the server at the replaced address must have a certificate that the guest trusts.
- The guest caches DNS, so a rule made in the middle of the work may act later. Our own answers are valid for 5 s.
- The relay works in the process of the VM: its crash switches the VM off. The default network does not depend on it.

## Structure

| Part | Responsible for |
|---|---|
| `ViyProtocol/Network.swift` | Types of the rules, the log, the state |
| `ViyNetwork` (a new module) | Packets, DNS, TLS, rules, queues, log, pcap. Without sockets, so unit tests check all of it |
| `ViyRunner/Network/` | Socket, `vmnet`, methods |
| `viy-guest-daemon` | `net.owners`: which process holds a port |

## Checks

Unit tests on real bytes. The live scenario `viy-e2e network <image>` on 13.6 and 27, with Accessibility and without: HTTPS, the log with the application, every rule, `.pcap`, saving and going on, speed against the ordinary network.
