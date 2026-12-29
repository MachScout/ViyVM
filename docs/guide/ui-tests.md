# UI tests without AI

`ViyTest` is a library for Swift Testing. The tests are ordinary Swift: they run on this Mac, and only the application under test is in
the VM. No model takes part, so a run costs nothing and does the same every time.

The same in Python, for pytest: [UI tests in Python](python-tests.md). A first version of a test can come
[from the work of an agent](make-test.md).

```swift
import Testing
import ViyTest

@Suite(.vm("sequoia")) struct MyApp {
    let vm = VM.current

    @Test func saves() async throws {
        try await vm.install(appURL)
        let window = try await vm.launch("com.example.app").window(id: "main")
        try await window.textField(id: "name").type("Alice")
        try await window.button(id: "save").click()
        try await window.element(id: "status").expect(.value("saved"))
    }
}
```

In `Package.swift` of the tests:

```swift
dependencies: [.package(url: "https://github.com/MachScout/ViyVM.git", from: "0.1.0")],
targets: [.testTarget(name: "UITests", dependencies: [.product(name: "ViyTest", package: "ViyVM")])]
```

The package holds only the library. `ViyVM.app` has to be installed, and the image needs Accessibility
(`viy image build … --accessibility`).

## What it does

- **The machine.** `.vm` on a suite gives one new copy of the image to all tests inside, also those in other files
  (`extension MyApp { @Suite struct Login { … } }`); on a test, a copy for it alone. Tests take turns, and between them the
  applications they opened are ended and the network rules are taken away. Files and settings stay: `between:` is for them.
  `fresh: .eachTest` and `afterFailure: .newMachine` give new machines more often, and `start: .saved` makes them cheap: they go on from a
  [saved desktop](saved-start.md) instead of booting. The machine is deleted at the end, and switches itself off when the test process is
  killed.
- **What to look for.** `button(id: "save")` finds by `accessibilityIdentifier`; also by name, by a regular expression, by place
  (`.first`, `[1]`), by the text of its row, `row("curl").button("Delete")`, or by any condition:
  `element(.button) { $0.isEnabled && $0.name == "OK" }`. More than one match is an error, not a guess.
- **Waiting.** There are no pauses to write. An action waits until its element is there, enabled, still, and not covered; `expect`
  waits until it is so, `never` that it does not happen. `within:` changes the 10 seconds; time in which the application does not
  answer at all is not counted, up to 30 seconds a step. For files and settings a command does the same:
  `vm.expect(run: "cat ~/note.txt", output: "Hello")`.
- **Files and commands.** `vm.copy(file, to: "/tmp/a")` and back with `from:`; `vm.run("ls ~")` gives `status`, `output` and `errors`, and
  `asRoot: true` runs it as root. `vm.chooseFile("~/notes.txt")` gives the open or save panel on the screen a file by its path and confirms.
- **Prepared images.** `VMImage("…").prepared("my-app", inputs: [appURL]) { vm in try await vm.install(appURL) }` runs the steps once
  and keeps the result; anew when the image or the inputs changed. If only the steps changed, raise `version:`.
- **Permissions.** `vm.grant(.fullDiskAccess, to: bundleID)`, `.accessibility`, `.systemExtension` and `.networkFilter`, and
  `vm.revoke`, do the same as [`viy grant`](permissions.md).
- **Conditions.** `.vm("sequoia", conditions: [.language("uk"), .freeSpace(megabytes: 500)])` for all tests of a machine,
  `vm.conditions.set(…)` for one; between tests they go back. See [Conditions](conditions.md).
- **The system.** `vm.markSystem()`, then `expectSystem(since:)` after an installation and `expectNothingLeft(since:)` after a removal: see
  [What changed in the system](system-changes.md).
- **Updates of the application.** `vm.install(old)`, then `vm.update(old, to: newApp)`: see [app-updates.md](app-updates.md).
- **Differences between versions.** `if vm.os >= .v(27) { … }` for a step, `@Test(.macOS(27...))` for a whole test.
- **Passwords.** `field.typeCredential("onedrive", .password)` types from the Keychain; the test never has the value.
- **Network.** With `.vm(…, network: true)`: `vm.network.block("example.com")`, `.dns(…)`, `.connections()`.
- **A failed test** has the line of the step, a screenshot, the elements, the events and, with `record: true`, a film. If the guest
  tools fell silent, `agent.txt` tells where they wait, and if the [picture stood still](command-line.md#when-the-picture-stands-still),
  `state.txt` tells how old the screenshot is. With `keepOnFailure: true` the machine is saved too, and `viy start <name>` goes on from
  the failure.

## Good to know

- When a field took nothing of what `type` typed, or only its end, it is typed once more and the output says "the typed text was
  lost"; if that comes often in one place, look at the application.
- `.timeLimit` also counts the time a test waits for its turn.
- macOS may [correct what is typed](conditions.md#corrections-of-typed-text), for example the first letter in TextEdit. The condition
  `.textCorrections(false)` stops that. `type` has the characters of the keyboard layout that is active in the VM; for others there are
  `paste` and `set`.

| Variable | |
|---|---|
| `VIY_TEST_IMAGE` | image for `.vm(.fromEnvironment(default: "…"))`. `viy test` sets it |
| `VIY_TEST_WAIT` | seconds to wait for a free place, 300 by default |
| `VIY_APP` | `ViyVM.app`, when it is not the one macOS finds |
| `VIY_MAC` | name of [another Mac](macs.md) from `viy macs`, where the machines run |

## Examples

[Examples/Tests](../../Examples/Tests/Examples) has short tests of TextEdit, the network and a small application of ours:

```bash
Examples/build-probe.sh --releases && VIY_TEST_IMAGE=sequoia swift test --package-path Examples
```

Without `--releases`, which makes two versions of that application, the tests of updates are left out.

[Examples/LuLu](../../Examples/LuLu) tests somebody else's application: the firewall [LuLu](https://github.com/objective-see/LuLu)
4.6.0, with its system extension, alerts, rules and settings. LuLu itself is not in this repository: download it and say where it is.

```bash
cd Examples/LuLu && LULU_APP=~/Downloads/LuLu.app VIY_TEST_IMAGE=sequoia swift test
```

The image needs Accessibility, the VM needs the internet, and the password of its user has to be among the
[accounts](accounts.md#the-user-of-a-vm).

## On several versions of macOS, and on CI

`viy test UITests --macos 13,15,27` runs them on one version after another and makes one report. How to do that on CI is there too:
[One command for all versions of macOS](test-runs.md).
