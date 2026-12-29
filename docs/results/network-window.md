# A window for the network of a VM: results

Date: 2026-12-26. Design: [a window for the network of a VM](../design/2026-12-26-network-window.md). Host: macOS 27.4 (M1 Pro), busy with other work,
with a load between 7 and 100. The VMs were copies of 13.6 and 27.3.1.

`LiveTests/theNetworkWindowWorks` in `Host/Tests/ViyVMAppTests` does what is in the table with the window and a VM of its own, made from the image named in
`VIY_LIVE`. Then an optimized build of the application was tried on 27.3.1, with clicks and typing sent to its windows from within.

| Ready when | State |
|---|---|
| 1. A request is in the list within two seconds | yes, 13.6 and 27.3.1: `curl`, `example.com`, the address and port, the state and both sizes after 0.3–1.0 s |
| 2. Blocking from a line, taking back one rule | yes, both: the next request fails and is shown as blocked; after the rule was taken back the request works, and the rule for DNS was still there |
| 3. DNS answer, delay, *No network*, changes of others | yes, both; a delay of 200 ms each way makes a connection take more than 0.4 s; what `viy net` sets is in the window at its next look |
| 4. Recording | yes, both: `tcpdump` finds the request in the file. *Show in Finder* was not clicked |
| 5. No stutter with 5000 lines | yes: 14–19 ms was the longest pause while the list was scrolled as with two fingers, at a load of 7 to 28. See below |
| 6. Off, without control | yes, both, and in the running application; the text for a Mac with macOS 15 only by a unit test |
| 7. Unit tests and pictures | yes; the pictures in both languages were looked at |
| 8. Guides and changelog | yes |

## What we learned

- **A table of SwiftUI is slow to change, not to scroll.** One change of a full list costs about 80 ms on the main thread in a debug build, nearly all of
  it in SwiftUI and AppKit. So nothing is changed while somebody scrolls; what is new waits for the end of the movement.

  | Optimized build, 5000 lines | Load 7–28 | Load 100 |
  |---|---|---|
  | At rest, a look each second | 73–78 ms | 130 ms |
  | Scrolled as with two fingers | 14–19 ms | 215 ms |
  | Scrolled without word of its beginning, as by the keyboard | 39–53 ms | 189 ms |
  | Typing into the filter | 106–171 ms | 249 ms |

- **A full list and somebody who reads.** With each new line the oldest one goes, and what one reads would move up. So a list that is not at its end keeps
  up to twice as many lines. Lines that have gone don't come back when something happens in their connections later.
- **A number that was shown but not sent.** SwiftUI told the field nothing when it was entered and left while the application was busy: the window showed
  2000 kbit/s, and the VM had no limit. Now what stands in a field that nobody types in is sent half a second later. A test does this with a real field.
- **Sizes that can't be.** Two of about 900 connections had "sent" 134 MB and 1.28 GB. The second one was recorded: the server had closed it and answered
  late packets with resets, and macOS 27.3.1 answered these with resets of number 0. The engine took the distance to that number for data. A reset
  counts nothing now.
- **A rule can only be taken back by its host**, and then all rules for that host go. The window adds the others again in the same request, so that there is
  no moment without them, and their order stays.

## Not checked

*Network…* in the menu bar with the application in front, by a person: the item is there and does the same as the menu of a machine. Scrolling with a real
trackpad was not measured. *Show in Finder* is the same call as elsewhere in the application. A Mac with macOS 15. A recording that reaches 1 GB was
only drawn. VMs with macOS 14, 15 and 26.
