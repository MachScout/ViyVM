# Tests of application updates

A new version often works well on a clean Mac and breaks on one where the old version was used: a setting is forgotten, a permission has
to be given again, an old helper runs on. With [`ViyTest`](ui-tests.md) a test installs an old version, uses it, updates it, and looks
at what is left. The same in Python: [tests in Python](python-tests.md#updates).

```swift
import Testing
import ViyTest

let releases = URL(filePath: "/path/to/releases"), newApp = URL(filePath: "/path/to/MyApp.app")

@Suite(.vm("sequoia", fresh: .eachTest)) struct Updates {
    let vm = VM.current

    @Test(arguments: try AppVersions(in: releases).last(3)) func updates(from old: AppVersion) async throws {
        try await vm.install(old)
        let before = try await vm.launch(old.id).window(id: "main")
        try await before.checkBox(id: "sounds").click()
        // … save a document as ~/report.txt

        let update = try await vm.update(old, to: newApp, keeping: ["~/report.txt"])
        #expect(update.version == "2.0" && update.keepsPermissions)

        let after = try await vm.launch(old.id).window(id: "main")
        try await after.checkBox(id: "sounds").expect(.value(true))
        try await update.expectDataKept()
        try await update.expectNothingOld()
    }
}
```

`fresh: .eachTest` matters: without it the second test begins with the settings and the application that the first one left.

## Old versions

`AppVersions(in: folder)` finds `.app`, `.zip`, `.dmg` and `.pkg` in the folder and in the folders inside, also a package in a disk image,
and puts them in order, the oldest first. It is a collection: use it whole, `.last(3)`, `[versions.oldest]`, or `.filter { … }`.
`AppVersion(file)` reads one file.

- Everything is read on this Mac, and nothing of it is run. What was unpacked is kept in the folder `unpacked` beside the images, until
  the archive changes or goes.
- Versions are compared by their numbers, so 1.10 is newer than 1.9, and a word makes an earlier one: 2.0b1 is older than 2.0. When the
  versions are equal, the build decides.
- Of several files with the same version and build one is taken, and the output says which.
- If there are different applications in the folder, say which one: `AppVersions(in: releases, of: "com.example.MyApp")`. Give both
  identifiers when it has changed.
- A disk image with a password or with a licence to agree to has to be unpacked by you.

## Ways of updating

| `by:` | What happens |
|---|---|
| `.replacing` | The old version is quit, and the new one put in its place. The usual way for `.app`, `.zip` and `.dmg` |
| `.replacing(whileRunning: true)` | The same, but the old one runs on, as with some updaters and scripts |
| `.installer` | The package is installed by root, and nobody is asked. The usual way for `.pkg`. An old version that runs [goes on](#a-package-and-an-old-version-that-runs) |
| `.sparkle(signature:) { app in … }` | The old version updates itself, see [below](#sparkle) |

`update` ends the test when what is in the VM afterwards is not exactly the new version. It compares the signatures too, so two builds
with the same version are told apart. It does not start the new version, except with Sparkle.

An application that asks something before it quits, such as "Quit LuLu?" or whether to save a document, has to be quit by the test before
the update: only the test knows the answer. Without that `update` ends the test after 20 seconds.

### A package and an old version that runs

The installer of macOS quits nothing unless a script in the package does it, and that is what users of the package get too. Then
`vm.launch(id)` finds the application running, brings it to the front, and the test sees the old version. So quit it before the update, or
end it afterwards with `update.app.kill()`. To see whether your package takes care of it, call `update.expectNothingOld()` right after the
update: it names a process that runs since before.

## What is told afterwards

- `version`, `build`, `path`.
- `keepsPermissions`, and `permissionsLost` with the reason. macOS remembers with a permission the designated requirement of the
  signature, and gives the permission to whatever meets it. This follows from the two files, so `new.permissionsLost(since: old)` tells it
  without a VM. An application that is signed without a certificate loses its permissions with every build. The permissions in the VM are
  not looked at.
- `changes()`: settings that are new, changed or gone since the moment before the update, files of `keeping:`, and files that are new or
  gone in `~/Library/Application Support`, also in that of a sandbox. `expectDataKept(except:)` ends the test when something is gone or a
  setting has changed; `*` in `except` stands for anything. Settings are named without their values, because a value may be something
  private.
- `oldParts()`: processes that run since before the update, helpers in `/Library/PrivilegedHelperTools` and system extensions of another
  version than the new application has in it, launch daemons and agents whose program is gone. `expectNothingOld(within:)` waits until
  there is nothing of that: helpers and extensions change only after the new version has started.

Ask for these after the new version has been started and used: a setting is most often lost then.

## Sparkle

```swift
let update = try await vm.update(old, to: AppVersion(newZip), by: .sparkle(signature: "7cLALFUH…") { app in
    try await app.menuBar.menuItem("Check for Updates…").press()
    try await app.button("Install Update").click(within: 60)
    try await app.button("Install and Relaunch").click(within: 120)
})
```

The library serves a feed that offers the new version, starts the old one with the address of the feed, and does your steps. The feed is in
the VM itself, on `localhost`, so nothing on this Mac is open to the VM, and the application needs no exception for http.

- `signature` is `sparkle:edSignature` of the archive: `sign_update` prints it, and it is in your own feed. It is checked before the VM has
  any work.
- The archive is the `.zip`, `.dmg` or `.pkg` that you publish, with a greater `CFBundleVersion`.
- It does not work when the old version has no `SUPublicEDKey`, when it demands a signed feed (`SURequireSignedFeed`), or when its code
  gives the address of the feed by itself. The error says which of them it is.
- Your real server, its https and its feed are not tested.

## When macOS asks

macOS 14 to 26 ask on the screen of the VM whether `viy-guest-daemon` may read the data of an application in a sandbox, and all versions ask
that about files of `keeping:` in Desktop, Documents and Downloads. This is about ViyVM and not about your application, so the library
presses *Allow* there, and nowhere else. It takes about 6 seconds. Your own steps that read such files get the question too: answer it with
`vm.dialog(containing: "viy-guest-daemon")`, or keep the files of a test in the home folder itself.

macOS does not ask about an application whose certificate is of the same team as that of the guest tools, nor about one without a
certificate.

## What it can't do

- On macOS 27 nobody else gets into the data of an application in a sandbox, and macOS does not even ask. The update works all the same;
  `changes()`, `expectDataKept()` and `keeping:` end with an error that says so. A person can let in `viy-guest-daemon`, the program of the
  guest tools, in the VM: *System Settings › Privacy & Security › Files & Folders*. Best in the image that the tests start from.
- Settings that an application keeps under another name than its identifier, for example for a group of applications.
- Login items and background items are seen only by their processes.
- The question of macOS at the first start of a downloaded application does not come: what is copied into the VM has no mark of the
  internet.

## Example

[AppUpdates.swift](../../Examples/Tests/Examples/AppUpdates.swift) updates a small application of ours, also a version that does it wrong:

```bash
Examples/build-probe.sh --releases && VIY_TEST_IMAGE=sequoia swift test --package-path Examples --filter AppUpdates
```
