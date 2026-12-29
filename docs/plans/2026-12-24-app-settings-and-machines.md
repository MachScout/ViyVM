# ViyVM.app, second round: work plan

Design: [../design/2026-12-24-app-settings-and-machines.md](../design/2026-12-24-app-settings-and-machines.md), approved on 2026-12-24. The rules are the same as in the [plan of the first version](2026-12-23-first-version.md), section 3.

| No. | Task | Files | Check |
|---|---|---|---|
| 1 | Language: `tr("English", …)`, a table with the Ukrainian texts in the code, the choice in `settings.json`, `viy config language`, a notification to the other processes | `ViyCore/{Speech,Words}.swift`, `Home.swift`, all texts of `ViyVMApp` and `ViyRunner/Window` | Unit tests: every key of `tr` has a translation, the placeholders match, there is no Cyrillic outside the table; `settings.json` loses no fields. Live: the window of a VM switches without a restart |
| 2 | Settings (General, New Machines, Agents) and the menu "Machine", from one shared list of actions | `ViyVMApp/{Settings,Actions}.swift`, `ViyVMApp.swift`, `MachinesView.swift` | Unit tests: the actions, and which of them are disabled in which state, are the same in the menu, in "···" and in the context menu; pictures of the windows in both languages |
| 3 | `viy credentials show / edit`, confirmation by the person | `ViyCore` or `ViyRunner/Credentials`, `viy/Credentials.swift` | Unit tests with a store in memory: changes, refusals, no value in errors. Touch ID and the real Keychain: together with the owner |
| 4 | The window "Passwords" | `ViyVMApp/Passwords.swift` | Unit tests: hiding after 60 s and when the focus is lost, unsaved changes; secure input only in the field |
| 5 | More folders for VMs, "Move…" | `ViyCore/{Home,Cloner,Mover}.swift`, `viy/`, `ViyVMApp` | Unit tests with two folders; live: a copy between the internal disk and an external disk (with test VMs) |
| 6 | `viy set`: processors, memory, screen, MAC, network, sound, folders | `ViyCore/VMBundle.swift`, `ViyCore/Setup.swift`, `ViyRunner/VMConfiguration.swift`, `viy/Set.swift` | Unit tests: limits, refusals, an old VM without the new fields. Live on 13.6 and 27.3.1: criterion 4 |
| 7 | Retina | `VMConfiguration`, `Screen/`, `Input/` | Live: a click hits the same element with Retina and without it |
| 8 | Making the disk bigger | `ViyCore/DiskGrowth.swift`, `viy-guest-daemon` | Unit tests on a small file with the same kind of partition table; live: criterion 6, together with recovery and a check of APFS |
| 9 | The configuration window, "Settings of …" | `ViyVMApp/ConfigurationSheet.swift` | Unit tests: the buttons in each state; pictures |
| 10 | The builder with a VM as its result, `viy create`, the model v1/v2 | `ViyImageBuilder/{Builder,Catalog}.swift`, `viy/Create.swift` | Unit tests: names that are taken, old build records, refusing v2 for 13.6. Live: an installation from a file, interrupting it and going on |
| 11 | The form "New machine", and the row of the table during an installation | `ViyVMApp/{CreateSheet,Builds}.swift` | Unit tests; pictures; criterion 7 |
| 12 | Results, README | `docs/results/app-settings-and-machines.md` | The criteria of the design, section 11 |

Order: by number. After 1, 2, 4, 5, 9 and 11 there is a built `build/ViyVM.app` and a commit.

**Departures from the design.** The translations are a table in the code, not `.lproj` files: `viy` also works outside the bundle, where there are no resource files beside it, and the same test checks the table. The texts are worded so that no plural forms are needed ("rules: 3").
