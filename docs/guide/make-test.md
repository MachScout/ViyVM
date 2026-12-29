# Tests made from the work of an agent

An agent works through a task in a VM once. ViyVM writes a test from what it did, and the test runs without AI: in Swift, with
[`ViyTest`](ui-tests.md).

Ask the agent for it with the task: "… and make a test of it in Tests/SavesANote.swift". It calls the tool `vm_make_test` at the end. Or
make the test yourself, while the VM still runs:

```bash
viy make-test test-1 Tests/SavesANote.swift --name "saves a name" \
  --expect '{"element":{"id":"status"},"value":"saved Olena"}'
```

```swift
/// Made by `viy make-test` on 2026-12-25 from what an agent did in the VM test-1 (macOS 15.6.1).
/// It takes files of this Mac; elsewhere their paths may be others.
@Suite(.vm(.fromEnvironment(default: "sequoia"))) struct ProbeTests {
    let vm = VM.current

    @Test func savesAName() async throws {
        try await vm.install(URL.homeDirectory.appending(path: "Downloads/Probe.app"))

        let probe = try await vm.launch("Probe")
        let window = probe.window(id: "main")
        try await window.textField(id: "name").type("Olena")
        try await window.button(id: "save").click()

        try await window.text(id: "status").expect(.value("saved Olena"))
    }
}
```

Without a file the command prints the test. A file that is already there is never written over.

## What proves the work

A test that only clicks proves almost nothing. Say what has to be so at the end:

| Expectation | It is so when |
|---|---|
| `{"element":{"id":"status"},"value":"saved"}` | the element is there and has exactly this value |
| `{"element":{"name":"Total","value":"12"}}` | the element is there and has this in its value |
| `{"window":"Settings"}` | a window has this in its title |
| `{"app":"Notes"}` | the application runs |
| `{"text":"Ready"}` | text recognition finds it on the screen |
| `{"file":"~/note.txt"}` | the file is in the VM |
| `{"command":"cat ~/note.txt","output":"Hello"}` | the command ends with 0 and writes this |

`"gone":true` turns it around, but not for a command. Each is checked in the VM before the test is written; when one is not so, there is
no test, and the answer says what is there instead. Commands may run many times, so they should only look.

What the agent waited for on the way (`wait` with `for`, `vm_wait_for`) is checked in the test at the same place.

## What is in the test

- **The machine**: the same image, network control when it was used, [conditions](conditions.md) such as the language or the clock, the
  applications and files that were copied into the VM, with their paths on this Mac, and the permissions that were given.
- **The steps** of one client: without `--client` the last agent, or else the command line. Looks, failed tries, pauses and commands that
  only read are left out. A click into a field and the text typed after it are one step.
- **Elements instead of coordinates.** While an agent works, ViyVM keeps in the [journal](journal.md) which element each click went to,
  also a click by coordinates. The test looks for it by its identifier, else by role and name, else by the text of its row, and by its
  place among others only when nothing else tells it from them. Applications with an `accessibilityIdentifier` for everything that
  matters give the best tests.
- **Accounts** stay `typeCredential`. The values are neither in the journal nor in the test.

## Where a person has to look

The test has a comment above each step that may not work the next time, and the answer says how many there are:

- a click by coordinates where no element was found, or an element that only its place tells from others;
- a text, a title or a file name that looks like a date or a number of that one run;
- keys that paste what was on the pasteboard;
- something that `ViyTest` can't do: a click with a modifier key, or what a person did by hand in the window.

Read the test before you keep it, and run it: `VIY_TEST_IMAGE` runs it on another macOS.

What the agent found out with [`vm_system_changes`](system-changes.md) is not in the test, and the answer says so: `expectSystem` and
`expectNothingLeft` have to be added by hand.

## Good to know

- Only the last run of the VM is in the test. If the VM was stopped and started in between, the answer says so.
- Of a VM that is off or deleted a test can still be made, by its name or by the path of its journal. Then nobody checks the expectations.
- The look before a click takes about as long as `viy elements`, and never holds the click up for more than 0.3 seconds. An application that
  answers more slowly leaves its clicks as coordinates. Tests and people are not looked at.
- `launch` in a test opens an application without the windows of the last time. If the agent worked with a window that was still there,
  the test has to open it first.
