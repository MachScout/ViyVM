# A window for the network of a VM: design

Date: 2026-12-26. Status: approved by the owner on 2026-12-26. Extends the [design of the guest network](2026-12-23-guest-network.md) and the [second round of the app](2026-12-24-app-settings-and-machines.md).

Marks: **[decision]** means that the owner said so; **[proposal]** is the author's choice.

## Why

The owner asked whether the network of a VM can be configured in the app. Today the app has the mode, the MAC address and a submenu with ready speeds. The log of connections, blocking, answers of DNS and the recording of packets are only in `viy net` and in the tools for agents. A person should be able to do the same in ViyVM.app. **[decision]**

**Not in this design:** new methods of the protocol; other rules for agents (`viy policy`) or another control by a person; rules that outlive switching off; contents of connections; graphs; a button in the window of the VM itself.

## Where it lives

| Approach | For | Against |
|---|---|---|
| **A. A window of its own in ViyVM.app, one per VM (chosen) [proposal]** | Stays open beside the screen of the VM while a person works there; two VMs can be watched at once | One more kind of window |
| B. A sheet, as for the settings | Like its neighbours | Covers the list of machines, and has to be closed to do anything else |
| C. A panel in the window of the VM, as the event log | Nearest to the screen | A VM without a window has none; much interface in the process that runs the VM |

The menu of a machine gets **Network…** right after *Settings…*. The submenu that is called *Network* today stays for quick work, is called **Network Speed** and comes right after it. **[proposal]** The item works for every machine, also for one that is off or has no control: then the window says what to do.

## The window

```
┌ Network of “test-app” ──────────────────────────────────────────────────────────────────────┐
│ [ All | Connections | DNS ]  [ Filter                    ]  Clear │ SPEED                   │
│ Time     Type   Application  Name             Address       State │ Speed     [ 3G        ▾]│
│ 12:01:03 DNS A               api.example.com  192.0.2.10    found │ Delay     [ 100 ] ms    │
│ 12:01:03 TCP    curl         api.example.com  192.0.2.10:443 open │ Loss      [   0 ] %     │
│ 12:01:07 TCP    Safari       ads.example.net  192.0.2.77:443      │ Down      [ 780 ] kbit/s│
│                                                           blocked │ Up        [ 330 ] kbit/s│
│                                                                   │ No network         [ ]  │
│                                                                   │ BLOCKED HOSTS         + │
│                                                                   │ *.example.net refused − │
│                                                                   │ DNS                   + │
│                                                                   │ api.example.org none  − │
│                                                                   │ RECORDING               │
│                                                                   │ [ Record Packets ]      │
│ 1 open · 3 in the list                                            │ [ Reset All Rules ]     │
└───────────────────────────────────────────────────────────────────┴─────────────────────────┘
```

### The list

- One line for each connection and each question to DNS: time, type, application, name, address or answers, state in words with a sign, sent, received. What a rule did has a sign of its own. The log does not know which application asked DNS, so that is left empty; an application that the guest tools could not name is a dash.
- The newest line is at the end and stays in sight. Who has scrolled up is left alone until they come back to the end.
- The filter looks into the name, the application, the addresses and the state. *Clear* empties only this window, not the log: tests and agents read that too.
- The whole log is read once, then each second only what is new or changed since the last cursor. The window keeps the newest 5000 lines, as many as the log keeps of each kind.
- The menu of a line: *Block “api.example.com”…*, *Answer DNS for “api.example.com”…*, copy the name or the address. When a rule fits the line, also a wide one such as `*.example.com`, it can be taken back there: *Unblock “*.example.com”*, *Take Back the DNS Answer for “api.example.com”*. The host is in the text because lines move.
- After the VM stops, the lines stay for reading. When it runs again, the list begins anew.

### The rules

- They show what holds now, also what an agent or the terminal has set, and every change holds at once, as in *Rules for Agents*.
- Speed: a ready one or own numbers for delay, loss, down and up. A number is sent with Return or when its field is left, not while it is typed.
- Blocked hosts: a name, `*.name`, an address or a network; all ports or one; refuse at once, or say nothing so that the application waits. An open connection is cut too.
- DNS: addresses, not found, refused, or no answer. Below: delay and loss of DNS, and *Only plain DNS*, since `viy net` has them too.
- `−` takes back just that rule; a click on a rule changes it. *Reset All Rules* takes back everything.
- A rule that the VM refuses says why in the sheet where it was typed, and the sheet stays open.

### Recording

*Record Packets* writes a new `.pcap` file into the folder `recordings`, as `viy net capture start` does when no file is named. While it goes on there are the number of packets, the size and *Stop*; after that *Show in Finder*. A line says that the file holds contents: all that was sent and not encrypted. It also shows a recording that an agent or the terminal has begun, and says when a file has reached its end of 1 GB.

### Without control

| The VM | The window says |
|---|---|
| Runs without control | Its packets don't go through ViyVM, so they can't be shown or changed. It can't be switched on now, because macOS there would lose its network. Stop the machine, choose *Under control* in *Settings… › Network*, start it again. Button *Settings…* |
| Is off, control chosen | The list begins when the machine runs. Rules hold until it is switched off; a saved machine keeps them |
| Is off, another mode | The same as in the first line, without stopping |
| This Mac has macOS 15 | Network control needs macOS 26 or later on this Mac |

## How it works

- Nothing new in the protocol: `vm.net_log` with its cursor, `vm.net`, `vm.net_set`, `vm.net_capture_start`, `vm.net_capture_stop`.
- **Taking back one rule.** `remove` takes a host and removes all its rules: every port, and the answer of DNS as well. So the window sends `remove` and in the same request adds the others again, from that place on. The runner applies `remove` first and appends in the order given, so the other rules and their order stay (the first rule that fits wins), and there is no moment without them. The same with another rule in its place is *change*.
- Each request to the runner has a connection of its own: after a change the runner asks macOS in the VM to forget its answers of DNS, which can take seconds, and the list has to go on. Changes go one after another, each worked out from the rules that hold then.
- The model asks through a closure that tests replace. The window reads by itself, so it works while the window with machines is closed.
- The runner checks a rule; the app repeats none of that and shows its answer.

## Ready when

1. In a real VM: a request of `curl` is in the list within two seconds, with application, name, address, state and sizes.
2. Blocked from its line, the next request fails and is shown as blocked; with that rule taken back it works, and the other rules are as before.
3. An answer of DNS, a delay and *No network* act as in `viy net`; what `viy net` changes appears in the window.
4. A recording is readable by `tcpdump` and is shown in Finder.
5. With 5000 lines the window does not stutter while it is scrolled.
6. A VM that is off, and one without control, say what to do.
7. Unit tests: pages of the log, a new run, the filter, taking back one rule, the numbers, what the window says in each state. Pictures in both languages, looked at.
8. The guides of the network and of the app, and a line in the changelog.

## Tried before writing

Small programs on macOS 27.4, not in the app:

- With `scrollTo` a SwiftUI table follows its end, but it also pulls back a person who has scrolled up. A small helper on the `NSScrollView` under it does both right.
- One change of a table takes 13 ms with 1000 lines, 34 ms with 5000, 58 ms with 10,000. Hence 5000 and one change a second.
- A number field of SwiftUI hands over what is typed before Return is pressed. So the fields hold text, and send it when it is finished.
- Windows opened by the name of a VM: a second request brings the open one to the front, and they stay when the first window is closed. To be seen once more in the app itself.
