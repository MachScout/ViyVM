# Library for tests without AI: design

Date: 2026-12-23. Approved by the owner. Extends the [design of the first version](2026-12-23-first-version.md), item 4 of "Not in the first version".

Marks: **[decision]** means that the owner said so; **[proposal]** is a choice of the author of this design, which can be changed.

## Why

**[decision]** The owner wants waits on the AX of the system and of third-party applications, for automatic testing without AI and with screenshots.

That is, an ordinary test that does the same thing every time: it takes a clean VM, installs the application, clicks, waits for elements, windows and dialogs of the system and of other programs, and after a failure shows what was on the screen.

## What it looks like

```swift
import Testing
import ViyTest

@Suite(.vm("ventura-13.6-built-ax"))
struct SaveTests {
    let vm = VM.current

    @Test func savesText() async throws {
        let edit = try await vm.launch("TextEdit")
        try await edit.element(.textArea).type("Hello")
        try await vm.keys("cmd+s")

        try await edit.textField(id: "saveAsNameTextField").type("note")
        try await vm.keys("cmd+shift+h")   // save into the home folder
        try await edit.button(id: "OKButton").click()

        try await edit.window(containing: "note").expect(.exists, within: 5)
        #expect(try await vm.run("ls ~").output.contains("note"))
    }
}
```

It is started with `swift test` or the button in Xcode. A failure is shown on the line of the test, with a screenshot and the tree of elements next to it:

```
✘ savesText() SaveTests.swift:15
  No button with id "OKButton" in TextEdit after 10 s.
  Buttons there: "Save" #SaveButton [disabled], "Cancel" #CancelButton
  Attached: screen.png, elements.txt, events.txt
```

## What runs where

| Where | What |
|---|---|
| Host | The tests. `swift test` or Xcode builds and starts them; the mouse, the keyboard, screenshots, the film and the network rules come from there |
| VM | The application under test, and the guest tools from the image: they read elements and windows and run commands |

Xcode, Swift and the code of the tests are not needed in the VM. After a change in a test neither the VM nor the image has to be rebuilt.

## Approaches

| Approach | For | Against |
|---|---|---|
| **A. A Swift library for Swift Testing (proposed)** | Conditions, loops and helper functions are ordinary Swift; Xcode, reports and CI are there already; the existing client of the VM is in Swift too | Only for those who write Swift |
| B. Scenarios in YAML files, `viy test file.yaml` | Nothing to build; anybody can write them | Conditions and repeats would need an invented language of our own; there is no debugger |
| C. XCUITest in the guest itself | A tool of Apple, many examples | A test program has to be installed and signed in every guest; it does not control the VM and its network; input comes from inside the system that is being tested |

B can be added later on top of A. Simple scripts are possible already: `viy wait`, `viy act` and `viy exec` have `--json` and exit codes.

## What is in the first version

### The VM

- **[decision]** Many tests can run on one VM. The VM lives where `.vm` stands:

  ```swift
  @Suite(.vm("ventura-13.6-built-ax")) struct MyApp {}     // one VM for everything inside

  extension MyApp { @Suite struct Login { … } }            // Login.swift
  extension MyApp { @Suite struct Saving { … } }           // Saving.swift

  @Test(.vm("ventura-13.6-built-ax")) func firstLaunch()   // a VM for this test alone
  ```

  The VM is a new copy of the image, named `test-…`; it is deleted after the last test. With `.vm(…, fresh: .eachTest)` every test of the suite gets a new one.
- On a shared VM the tests take turns, because the screen and the focus are one. The library sees to this itself, `.serialized` is not needed. The order of the tests is not guaranteed, so a test must not rely on the one before it.
- Before each test on a shared VM the library closes the applications that the previous one opened, and resets the network rules. Files and settings stay; `between: { vm in … }` is for them.
- If the VM stops answering, the next test gets a new one. With `afterFailure: .newMachine` this happens after every failure.
- **A prepared VM.** Installing the application and giving permissions can be done once:

  ```swift
  static let ready = VMImage("ventura-13.6-built-ax").prepared("my-app", inputs: [appURL]) { vm in
      try await vm.install(appURL)
  }
  ```

  After that the suite writes `.vm(Self.ready)`. The result stays on the disk. It is made anew when the image, the name or the contents of `inputs` have changed. The library does not see changes in the code of the preparation itself; `version:` is for them.
- The VM boots every time: usually 15–35 s.
- One test VM runs at a time. If both places that macOS gives are taken by other VMs, the test waits up to 5 min and says what exactly it is waiting for. The library does not stop VMs that are not its own.
- If the tests are stopped in the middle, the VM switches off by itself, and the next run cleans it up. The library touches only VMs with its own mark in their description: the name `test-…` alone is not enough, `viy-e2e` uses it too.
- `keepOnFailure: true`: after a failure the VM saves its state and switches off. `viy start <name>` goes on from exactly the place where the test failed. Its name is in the report; a person deletes it. On a shared VM this keeps the first failure, and the rest of the tests go on with a new VM.
- Other parameters: `network: true`, `record: true` (a film).

### Finding elements

- **[decision]** Buttons, windows and the rest can be found by identifier, not only by name. For an application of your own this is the main way: an identifier does not depend on the language and the text.

  ```swift
  vm.app(id: "com.example.MyApp")          // an application by its bundle ID
  app.window(id: "main")                   // a window
  app.button(id: "login.submit")           // role and identifier
  app.element(id: "status")                // any role
  app.window(id: "main").group(id: "form").textField(id: "email")
  app.button("Save")                       // by name, when there is no identifier
  app.element(.checkBox, name: "Remember me", value: 1)
  app.element(.row) { $0.name?.hasPrefix("Order") == true }   // a condition of your own
  ```

- Marks can be combined: `id`, role, subrole, name, value, state; in an application, a window or another element. A name has to match as a whole; for a part of it there is `containing:`. `expect`, `never` and `vm.dialog` search in the same way.
- Identifiers can be seen in `viy elements` as `#OKButton`, and after a failure in the attached tree. That is where to take them from.
- Identifiers such as `_NS:34` are made up by macOS itself, and they change between versions. The library refuses to search by them and explains why.
- The description of an element looks for nothing until something is done with it. So it can be declared in advance.
- If several elements fit, that is an error with a list, not a random choice. The right one is taken with `.first` or `[2]`.
- Windows and dialogs of the system and of other programs work in the same way: `vm.dialog(containing: "would like to access").button("OK").click()`. The library itself never clicks to allow anything.

### Actions

- `click`, `doubleClick`, `rightClick`, `drag`, `type`, `keys` are the real mouse and keyboard, from the host. `type` first selects everything that is in the field, so the new text replaces it; `type(…, append: true)` adds to it. `press` and `set` go through Accessibility.
- Before an action the library waits until the element is there, is enabled, has stopped moving and is not covered by another window. Up to 10 s by default.
- `vm.typeCredential("onedrive", .password)` types a value from the Keychain. The test does not get it.
- `vm.install` installs an `.app`. A `.pkg` needs the password of an administrator, so in the first version the test goes through the installer itself, with `typeCredential("macos", .password)`.
- `vm.run`, `vm.copy`, `vm.launch`; for the network `vm.network.set(.preset(.slow))`, `block`, `dns`.

### Expectations

- An element: exists, is gone, enabled, disabled, focused, has a value.
- A window, an application, an event, a connection, a DNS lookup, a text on the screen.
- `never(…, for: 3)`: it did not happen in this time. For example, the application did not show a second dialog.
- An expectation that is not met stops the test. For ordinary values there is still `#expect`.

### Screenshots and the report

- `vm.screenshot("after login")` adds a screenshot to the report; also of a window or a part of the screen.
- Events, connections and the film in the report go back only to the beginning of this test.
- After a failure, also of an ordinary `#expect`, the report gets: a screenshot, the tree of elements, the state, the latest events, and with network control the latest connections.
- The files go into the usual attachments of Swift Testing: Xcode shows them next to the test, `swift test --attachments-path` puts them into a folder, which has to exist already.

## Different versions of macOS

**[decision]** Most tests are the same for all versions; only single steps differ, for example giving Full Disk Access. The test says *what* is needed, and one function knows *how* to do it on this version.

```swift
@Test func scansProtectedFolders() async throws {      // the same for all versions
    try await vm.grant(.fullDiskAccess, to: "com.example.MyApp")
    …
}
```

- **Ready-made permissions.** `vm.grant` and `vm.revoke` for Full Disk Access and Accessibility go through System Settings as this version needs it, type the password with `typeCredential("macos", .password)` and check the switch. On a version for which the way has not been checked there is an error, "does not know how to do this on 15.x", and not a guess.
- **Differences of your own** are ordinary Swift, in one place:

  ```swift
  extension VM {
      func openLoginItems() async throws {
          switch os.major {
          case 13...14: …
          default: …
          }
      }
  }
  let format = vm.os >= .v(27) ? "ContentTypesPopup" : "FileFormatPopup"
  ```

- **A test for some versions only:** `@Test(.macOS(27...))`. On others it is skipped and marked so in the report, not as "passed". The version of an image is known from its description, so no VM is started for this.
- **A permission once:** put `grant` into `prepared { … }`, and all tests have it. For an application with the same developer signature macOS keeps the permission after an update too; for an ad hoc signature it does not.
- Giving a permission is itself better checked in a separate test on a VM of its own: `@Test(.vm(…))`.

For now images are built only for 13 and 27. 15 needs a build recipe of its own, or a ready VM through `viy image import` with the guest tools installed. They have not been checked on 15 yet.

## CI

A test on CI is the same `swift test`; there is no separate command. It has an exit code, a JUnit report (`--xunit-output`) and a folder with attachments.

**It needs a Mac of your own** with Apple silicon as a self-hosted runner. The cloud macOS runners of GitHub are virtual machines themselves, and Apple does not support macOS in a virtual macOS.

Once on that Mac: `ViyVM.app`, the images (copy the folder or build them there), a user who is logged in, the runner in the session of that user, sleep switched off.

```yaml
jobs:
  ui:
    runs-on: [self-hosted, macOS, viy]
    strategy:
      max-parallel: 1
      matrix:
        image: [ventura-13.6-built-ax, macos-27.3.1-v1-tools-ax]
    env:
      VIY_TEST_IMAGE: ${{ matrix.image }}
    steps:
      - uses: actions/checkout@v4
      - run: xcodebuild … build                      # the application
      - run: mkdir -p out && swift test --package-path UITests --xunit-output out/tests.xml --attachments-path out
      - if: always()
        uses: actions/upload-artifact@v4
        with: { name: "ui-${{ matrix.image }}", path: out }
```

What we add for this:

- `.vm(.fromEnvironment(default: "ventura-13.6-built-ax"))` takes the image from `VIY_TEST_IMAGE`: the same tests on 13.6 and 27.
- `VIY_TEST_WAIT`: how long to wait for a free place; 5 min by default.
- `Package.swift` in the root of the repository, so that `ViyTest` can be added by a git tag. It holds only the library, without the dependencies of `viy` and MCP.
- A cancelled job kills the process of the tests, and the VM switches off by itself: the process it belongs to is written in `viy.json`.

Films, screenshots and the tree of elements go into the attachments of CI: logins may be seen there. There are no passwords in the tree.

## What will not be in the first version

- Comparing a screenshot with a sample pixel by pixel. **[proposal]** The clock, the wallpaper and small changes of macOS would break such tests; checking elements is more reliable.
- Going on from a saved state (5–8 s instead of 15–35). It does not work while the screen of the Mac is locked, and two copies can't run together. We will add it if booting turns out to take too long.
- Two test VMs at the same time: two macOS 27 overload this Mac, and tests run out of time and fail for no real reason.
- XCTest, recording actions into a finished test, a store of images for several Macs, other languages.

## Limits

- Elements and titles of windows need an image with Accessibility (`-ax`). Without it there are input, windows, applications, events and text on the screen.
- Text on the screen is read by Vision on the host. Since the evening of 2026-12-23 it gives an error on this Mac. Elements are found without it. But on 27 it is used to check that the desktop is ready, and probably because of this its start now takes about 50 s.
- `type` enters only the characters of the US layout. For others it gives an error, and does not silently go around the keyboard. Cyrillic text goes in with `set`, through Accessibility.
- A program that supports Accessibility badly gives a poor tree. Then coordinates and text are left.
- Identifiers of other people's programs may change with a new version of macOS or of the program itself. Where there are none, the role, the name and the value are left.
- Names of buttons depend on the language of the guest. Our images are English.
- Network control needs macOS 26 on the host and can be switched on only at the start.
- While a person controls the VM in its window, the test gets `person_in_control` and stops.

## Structure

| Part | Changes |
|---|---|
| `ViyTest` (a new module in `Host`, a library) | Description of the VM, elements, actions, expectations, report. Built on `ViyCore` |
| `ViyProtocol`, guest tools | The field `identifier` of an element. The guest reads it already but does not pass it on, and leaves out groups without a name altogether; with an `identifier` they have to get into the list too. The same field for windows. Conditions with `id` in `viy wait` and `vm_wait_for`. Search within one application. Agents will see it in `vm_elements` too. Old guest tools give an error that says to update them, not an empty result |
| `viy run` | The VM switches off when the process of the tests is gone. Instead of the planned `--owner <pid>`, the process that owns the VM (its number and the time of its start) is written in `viy.json`: so the next run also knows which abandoned VMs to delete |
| `Examples/` | A package with tests of TextEdit, a permission dialog and the network: an example and a live check at the same time |

The library finds `ViyVM.app` by itself; `VIY_APP` gives another place. A project with tests adds `ViyTest` by a git tag, or as a local package by its path. For different versions of the library and `viy` we will add a clear error: so far only the number of the protocol is compared.

## What has been checked already

A trial on 2026-12-23 with Swift 6.4 and Xcode 27.2: an error thrown by the library is shown once, and on the line of the test. A file is attached both to it and to a failure of `#expect` or `#require`. One VM served suites from several files, without tests overlapping, and one test that was started alone.

A trial on the same day on 13.6 and 27.3.1, with temporarily changed guest tools:

| Where | 13.6 | 27.3.1 |
|---|---|---|
| Save panel, its buttons and the field for the name | `save-panel`, `OKButton`, `CancelButton`, `saveAsNameTextField` | the same |
| Choice of the format in it | `FileFormatPopup` | `ContentTypesPopup` |
| Window of System Settings | `main` | `Main` |
| The item Bluetooth in it | `com.apple.BluetoothSettings` | `com.apple.settings.bluetooth` |
| Link to Full Disk Access | opens the list | opens "Privacy & Security", one more step to the list |
| An application in this list | a row of a `Table` with a `CheckBox` | the list is an `Outline`; it was empty |
| Document window of TextEdit | only `_NS:34` | only `_NS:31` |

A trial of the package: a `Package.swift` in the root, with modules from subfolders, can be added by a tag; after a failure `swift test` gives code 1 and the JUnit file.

What 27 shows after "Add" was checked later: [results](../results/test-library.md). Not checked: whether the permission really stays after an update of the application.

Not checked for CI: starting a VM while the screen of the Mac is locked; work on another Mac; access to the Keychain from a job. To be checked on a real runner before CI is called ready.

Not checked: whether macOS asks for permission when tests from Xcode use VMs on an external disk; how long reading the elements takes when it is done often. Both questions belong to the beginning of the work.

## Checks

- Unit tests with a stub server of a VM: search by every mark, several matches, waits, texts of errors.
- `Examples/` on 13.6 and 27.3.1: 20 times in a row without random failures.
- A suite from several files on one VM: one copy of the image, tests don't overlap, after a failure the rest pass.
- `grant` on 13.6 and 27.3.1: the application really reads a protected folder, and after `revoke` it does not.
- Failures on purpose: the right line and all files.
- The process of the tests is killed: after 10 s the VM is off, and after the next run no `test-…` is left.
- Both places are taken: the test waits, and the other VMs are unharmed. `keepOnFailure`: the VM goes on from the place of the failure.

## Order

1. `identifier`, switching off without an owner process, the VM and copies, search, actions, expectations.
2. The report after a failure, screenshots, film, network, credentials.
3. Prepared VMs, `grant` and `revoke`, `.macOS(…)`.
4. Examples, README, live checks on both systems.
5. CI: a job on our own runner, cancelling a job, a locked screen.
