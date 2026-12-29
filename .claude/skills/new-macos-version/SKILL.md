---
name: new-macos-version
description: Teach ViyVM a new version of macOS as a guest - the catalog of installers, the recipe for Setup Assistant, the way to Accessibility and the permissions in System Settings. Use when Apple releases a macOS that viy image build or viy grant does not know, or when a build stops at an unknown screen.
---

# A new macOS version

## 1. Installer

Add it to `Host/Sources/ViyImageBuilder/Resources/catalog.json`: version, build, hardware model that the IPSW asks for, size, SHA-256 and
Apple's address. Take the sum from a real download from Apple's server. Downloading an installer and accepting its license needs the word
of the owner.

## 2. First start

From macOS 27 on the user is made by the first boot options, without Setup Assistant. Older systems follow a recipe,
`Resources/setup-<major>.json`: "what is written on the screen → what to do".

1. Install a clean system: `viy create clean-15 --ipsw <version> --accept-license`, and make an image of it before its first start.
2. Copy the nearest recipe and go through the screens step by step. The VM is kept, and the next run goes on in it:

   ```bash
   VIY_KEEP=1 build/viy-e2e first-start <clean image> <recipe.json>
   ```

3. Rules for a screen: name it by words that stand on no other screen; dialogs come first; clear every box that sends data; choose what
   needs no account and no network.
4. Text recognition reads a check mark as the letter V, and white on light not at all. Check the result with the guest tools later, not
   only on the picture.
5. Add the file to `Host/Package.swift` as an embedded resource and the version to the tests of recipes.

## 3. Accessibility and other permissions

- `AccessibilitySwitch.swift` turns on the switch for the guest tools when an image is built.
- `Host/Sources/ViyRunner/Permissions` goes through System Settings for `viy grant`: Full Disk Access, Accessibility, system extensions,
  network filters. Look at the pages with `viy elements <vm>` first; identifiers are steadier than names.
- Try every permission in both directions, twice in a row, and with a wrong password.

## 4. Updates and betas

`viy update` needs an entry in `BetaChannel.all`: the program and the catalog for betas, from `Seeding.framework` of that macOS. Without one it
says that it does not know betas of this version. Look whether the names of buttons in *Software Update* are still the same.

What comes after the first button is seen only in a real update: `build/viy-e2e updates <image> install`. It downloads many GB, accepts a
license and lasts an hour or more, so it needs the word of the owner. "98 %" that stands still for most of that time is no hang.

## 5. Prove it

- A whole `viy image build` from the installer, without a hand on it, more than once.
- All scenarios of the skill `live-checks` on the new image.
- Write into `docs/results/` what is different in this version, and change the list of versions in `README.md`,
  `docs/guide/images.md` and the help of `viy`.
