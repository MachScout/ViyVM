# What an application finds around it

Language, time, a full disk, a dark screen: `viy conditions` sets them in a VM and takes them back.

```bash
viy conditions demo --language uk --region UA --time-zone Europe/Kyiv
```

```bash
viy conditions demo --time "2027-03-28 02:59:50" --free-space 500MB --appearance dark
```

```bash
viy conditions demo
```

```bash
viy conditions demo --reset
```

Without options it tells how it is now, read from macOS there, and what was changed. What is not named stays as it is. `--reset` takes
everything back to what it was before the first change; together with other options it leaves only those. For each condition the answer
says what became of it and whether running applications notice. When one failed the exit code is 1, and the others are set all the same.

Agents have the tool `vm_conditions`. Conditions stay over a restart, in a saved VM and in copies of it, until they are taken back.

| Option | Who notices |
|---|---|
| `--language`, `--region` | applications that start from then on; Finder and the menu bar after a restart, with `--restart` |
| `--time-zone` | also running applications, if they listen |
| `--time` | everything |
| `--free-space` | everything |
| `--appearance light`, `dark`, `auto` | also running applications |
| `--accent` | applications that start from then on; some running ones |
| `--no-text-corrections` | applications that start from then on: see [below](#corrections-of-typed-text) |
| `--more-contrast`, `--less-motion`, `--less-transparency` | also running applications; `--no-…` switches off |
| `--text-size small`, `standard`, `large`, `huge` | macOS 14 or later, and only for applications that follow it, such as Finder, Mail and Notes |

Contrast, motion, transparency and text size can only be changed in System Settings, so ViyVM does it there: System Settings opens for some
seconds and is closed again, and the guest tools need Accessibility. macOS 13 has no text size of this kind. Up to macOS 26 more contrast
switches on less transparency too, and macOS leaves that on afterwards; a reset takes it back as well. Nothing is told as done that macOS
does not tell so itself; otherwise the answer says `FAILED` and why.

A time zone has the name of its file in `/usr/share/zoneinfo`, such as `Europe/Kyiv`, `Asia/Kolkata` or `UTC`. For Kyiv macOS 13 has only
the older name, takes the new one all the same, and tells `Europe/Kiev`.

## Corrections of typed text

macOS makes capital letters, corrects words, puts a period for two spaces, and typographic quotes and dashes for plain ones, while somebody
types in an application that lets it. So `hello` becomes `Hello` in TextEdit. This comes from macOS and not from ViyVM, and applications
have it for their users, so ViyVM leaves it on. To get exactly what `type` types there are three ways:

- `paste` instead of `type`: macOS corrects nothing in it.
- For one application, without a change of the VM:

  ```bash
  viy exec demo -- /usr/bin/open -b com.example.MyApp --args -NSAutomaticCapitalizationEnabled NO -NSAutomaticSpellingCorrectionEnabled NO
  ```

- For all that start from then on: `viy conditions demo --no-text-corrections`. It switches off the settings of the user that are in System
  Settings › Keyboard › Edit…, and `--reset` gives each one back as it was. An application that runs already has to be started again. One
  with a menu *Edit › Substitutions* may have choices of its own, which stay.

The state is `on`, `off`, or `partly` when only some are switched off.

## Language

For one application nothing of the VM has to be changed:

```bash
viy exec demo -- /usr/bin/open -b com.example.MyApp --args -AppleLanguages '(uk)' -AppleLocale uk_UA
```

A language keeps the region that the VM has, unless one is named or belongs to it, as in `pt-BR`. `--restart` restarts macOS in the VM
only when Finder still has another language, and waits until the desktop is ready again, about a minute. It needs the automatic login,
which images of ViyVM have.

## Time

`--time` takes a time in the time zone of the VM, a time with a zone such as `2027-03-28T00:59:50Z`, or `+30d`, `-2h` from the right time
(`s`, `m`, `h`, `d`). The clock goes on from there and macOS does not set it by the network. A saved VM that goes on later is as far
from the right time as it was. An hour that a change to summer time leaves out is refused; of one that comes twice it is the first.

- Certificates of servers are not valid at every time: far from today HTTPS fails, and so do logins.
- One-time codes that `viy type-credential` types are those of the right time.
- Events, films and the log of the network have the time of this Mac.

## Free space

The space is reserved and not written, so the disk of the VM takes no more place on this Mac. It is there from the moment of the command:
what an application writes then makes it less. At least 100 MB have to stay, because macOS and the guest tools need them. macOS may show
its own notice about a full disk, and delete what it can get again, such as caches. In a new VM it does so within some seconds after the
first command, and then there is more free than you asked for: 390 MB more on macOS 27.3.1, 60 MB on 26.6.2. When the amount matters, look
at `viy conditions <vm>` after ten seconds and give the command again. Finder may count files that macOS can delete as free and tell more
than `df`.

## In tests

```swift
@Suite(.vm("sequoia", conditions: [.language("uk"), .timeZone("Europe/Kyiv"), .time("2027-03-28 02:59:50")])) struct MyApp {
    let vm = VM.current

    @Test func aFullDiskIsNoticed() async throws {
        try await vm.conditions.set(.freeSpace(megabytes: 300))
        …
    }
}
```

What a test changes goes back before the next one, and `.time` begins at its moment again. `vm.conditions.current()` tells how it is,
`vm.launch("com.example.MyApp", language: "uk", region: "UA")` starts one application in another language. `.language("uk",
everywhere: true)` restarts the VM; for many tests give it to `.vm`, not to each test. A condition that macOS did not take fails the
test. Set conditions there and not in the steps of a prepared image: what was changed in those steps would go back too.

The same in Python: [tests in Python](python-tests.md#conditions).
