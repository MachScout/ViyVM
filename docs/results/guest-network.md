# Guest network: results

Date: 2026-12-23. Host: macOS 27.4, M1 Pro. Guests: 13.6 and 27.3.1 (model v1). Design: [../design/2026-12-23-guest-network.md](../design/2026-12-23-guest-network.md).

## How it works

- `viy start <vm> --net`, `network: true` in `vm_start`, "Start with Network Control" in ViyVM.app. Without this the VM has the ordinary network, and the network commands give `network_control_off`.
- Packets go through the process `viy run` into `vmnet` (shared mode). Root is not needed.
- `viy-guest-daemon` names the application: first by the sockets of the processes, and the rest by `nettop`, because Safari and Apple's services have no ordinary sockets. The network service of WebKit is shown as Safari.
- `viy net state|set|block|dns|allow|reset|log|capture`; `viy wait --connection|--lookup`; for agents `vm_network`, `vm_network_log`, `vm_network_capture` and two new kinds of conditions in `vm_wait_for`.

## Checks

`viy-e2e network <image>` passed on both systems.

| Check | 13.6 | 27.3.1 |
|---|---|---|
| HTTPS through the relay | yes | yes |
| Log: name, application (curl, Safari), size, state | yes | yes |
| Download of 60 MB: with the relay / without | 61 / 36 MB/s | 72 / 54 MB/s |
| DNS: an address of our own, "no such name", "refused", silence | yes | yes |
| Blocking by a name from DNS and by the name in TLS; other servers work | yes | yes |
| Delay of 200 ms each way: time to connect | 450 ms | 449 ms |
| Limit of 4000 kbit/s | 3611 (curl) | 3686 (the whole VM) |
| Loss of 20% each way: answers to 300 DNS queries (192 expected) | 193 | 182 |
| Loss of 100%, 3G, offline with the guest tools alive | yes | yes |
| Encrypted DNS closed (8.8.8.8 over HTTPS) | yes | yes |
| `tcpdump` reads the `.pcap` | yes | yes |
| Saving with rules and resuming; a copy without the rules | yes | yes |
| Packets lost by the host | 0 | 0 |

The speeds are one measurement each, on the internet, while the guest was downloading something by itself. They show that the relay is not a bottleneck, not that it is faster.

The engine in a debug build processes 100,000 full packets in 0.13 s. The unit tests use real bytes of TLS and DNS, and thousands of damaged packets.

## Found

- **Control can't be turned on in a running VM.** A trial on 13.6: after the network was replaced, the guest got no address within 10 s; putting the ordinary network back restored everything. So it is possible only at the start.
- The speed limit applies to the whole VM. macOS 27 downloads a lot by itself after the start, so the application gets less.
- macOS remembers the first step of DNS (`www` leads to `cdn`) and later asks only about `cdn`. The rules and the log take this into account.
- Connections that began and ended before the guest tools started are left without the name of the application; those open at that moment get it later.
- After some starts 13.6 has no address yet when `start --wait` has already returned. This is so with the ordinary network and with control (4 of 12 starts), so the relay has nothing to do with it. A script should wait for the network.
- **A VM with network control changes the addresses of the others (2026-12-25).** While it runs, its network holds 192.168.64.x, and ordinary VMs get 192.168.65.x. A VM that was saved in one network and resumed in the other asks for its old address for about 11 s. Now, after resuming, `viy` waits for the network before it says `guest_ready`: [saved-state.md](saved-state.md).
- Once macOS refused to resume a VM that had just been saved ("no more than two"), although only one other VM was running. It did not come up again in 20 repetitions, and the cause is not proven. Now `viy` keeps trying for up to 5 s in such a case and writes about it in `run.log`.
- Right after the start of 27, short connections were sometimes left without the name of the application (3 of 32 in a trial): the next request to the guest waited for the answer about the previous ones. Now several requests go at the same time, and in the same trial 32 of 32 were named. A very short connection under load may still be left without a name.
- `nettop` marks HTTP/3 with the word `quic4`, not `udp4`.
- After a connection is closed, the last packet of the server comes later, so the state `closed` appears a moment later.
- Since about 22:35 on 2026-12-23, Vision on this Mac can't prepare its model for reading text (`e5rt … Code: 13`): a picture with text gives an error even in another program, an empty one passes. The cause is unknown, and at the time of writing it had not gone away. The network scenario reads no text, so `viy-e2e` now only warns about the failed warm-up. The condition `text` and the click on "Shut Down" by a screenshot do not work during this time.

## Not checked

- A host with macOS 26. On macOS 15 network control is turned off on purpose: `vmnet` without root was not tried there.
- IPv6 in a live VM: only unit tests.
- HTTP/3 with a rule for a name: that the application really changes to TCP.
- The "Network" menu in ViyVM.app by hand; the call itself is checked by the live test of the application.
