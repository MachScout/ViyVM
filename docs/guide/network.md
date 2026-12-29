# The network of a VM

A VM has the plain network of this Mac, unless it is started with `--net`:

```bash
viy start demo --net --wait
```

Then its packets go through the process of the VM, which keeps a log and applies rules. Nothing changes in the VM, no root is needed,
and `viy` and agents reach it another way, so they work also while it is offline. Needs macOS 26 or later on this Mac.

```bash
viy net log demo --follow
```

```bash
viy net set demo --preset 3g
```

```bash
viy net dns demo api.example.com 10.0.0.5
```

```bash
viy net block demo '*.example.com'
```

```bash
viy net reset demo
```

- `set` takes a preset (`3g`, `edge`, `bad-wifi`, `slow`) or `--delay`, `--loss`, `--down`, `--up`, `--offline`, `--dns-delay`,
  `--dns-loss`.
- `dns` answers questions about a name, or everything under `*.name`, with addresses, `not-found`, `refused`, or `none` for silence.
- `block` refuses connections to a name, `*.name`, address or network; with `--drop` they wait in vain. `allow` takes such a rule back,
  also one of `dns`.
  A blocked address or network is closed for everything, also for DNS and link-local addresses. Only the router of the VM still gives it
  its address and answers its DNS.
- `capture start` and `capture stop` record the packets into a `.pcap` file for Wireshark. It holds contents; the log holds only names,
  sizes and times, and is not written to the disk.
- `viy wait demo --connection api.example.com` and `--lookup` wait for the application to ask.

## In the application

*Network…* in the menu of a machine opens a window with its connections and questions to DNS as they come: application, name, address,
state, sizes. The newest line stays in sight until you scroll up to read, and again when you come back to the end. The filter looks into
all of that. A red hand marks what a rule did.

- The menu of a line blocks its host, answers DNS for its name, or takes such a rule back.
- The rules on the right are those that hold now, also from an agent or Terminal, and a change holds at once. A number is sent with Return
  or when you leave its field. A click on a rule changes it, the minus takes back only that one.
- *Record Packets* writes a `.pcap` file into the folder `recordings` beside the folder with the VMs, and the folder sign shows it in Finder.
- *Clear* empties only the window, not the log. The window keeps the newest 5000 lines.

For a machine without network control the window says how to get it.

## How long it holds

Rules hold until the VM is switched off. A saved VM keeps them; a copy of it keeps the control but not the rules. Control can't be
switched on in a running VM: macOS there loses its network. A VM that should always have it gets `viy set demo --network control`.

## The address of a VM

```bash
viy ip demo --wait 60
```

It prints only the IPv4 address, so a script can take it as it is. `viy state` has it too, with `--json` as `ip`, and agents see it in
`vm_state`. It works with and without network control.

- The guest tools know the address. While they don't answer, and in a VM without them, it is the one that this Mac has given the VM since its
  start. That is said on standard error; with `--json` `source` is `leases` instead of `guest_tools`, in the state `ipSource`.
- When nobody knows it, the answer is the error `address_unknown`, never an old address. With `--wait` it is asked for again until it is there,
  for at most 600 seconds. After a saved state goes on that takes until the network is back.
- The network of the VMs is inside of their Mac. From there the VM answers, as long as a program in it listens and its firewall lets it. Other
  computers don't reach it, so the address from `viy ip demo --mac studio` is of use only on that Mac.
- Rules of [network control](#the-network-of-a-vm) also hold for what this Mac sends to the VM.

## What it can't do

- The contents of HTTPS are not seen. An HTTPS server at a replaced address needs a certificate that the VM trusts.
- DNS that is encrypted is neither seen nor changed; `--force-plain-dns` closes its known servers and iCloud Private Relay.
- macOS remembers answers of DNS, so a rule made in the middle of the work may act a little later.
- Speed, delay and loss are for the whole VM, not for one application.
- Applications are named by the [guest tools](guest-tools.md); without them the log has only addresses and names.
