# Permissions with one call: results

Date: 2026-12-24. Host: macOS 27.4, M1 Pro. Guests: 13.6 and 27.3.1; 14.6.1, 15.6.1 and 26.6.2 added 2026-12-25.

## What changed for users

- `viy grant <vm> <permission> <bundle id>` gives an application a permission through System Settings, `--revoke` takes it away. Agents have the same as `vm_permission`. The method of the runner is `vm.permission`.
- Permissions: `full_disk_access`, `accessibility`, `system_extension`, `network_filter`.
- `vm.grant` and `vm.revoke` of ViyTest call the same method, so there is one path to maintain. They also know `.systemExtension` and `.networkFilter`.
- The answer tells the state macOS shows at the end, read anew after the last step, and the steps. What is so already is told as such and needs no password.
- An error tells how far it came and what is on the screen. When nothing waits for permission the code is `permission_not_asked`: the application has to ask first.
- `viy clone` and `viy start` (and the tools of agents) say when no password is saved for the user of the VM, with the command that saves it. The note reads the names of accounts only, never values, and stays silent when the Keychain can't be read. `viy grant` checks it before it changes anything.

## How macOS asks

|  | 13.6 | 14.6.1 | 15.6.1 | 26.6.2 | 27.3.1 |
|---|---|---|---|---|---|
| Full Disk Access and Accessibility | a list with switches; rows without identifiers | as on 13, but rows with identifiers (`X_Toggle`) | the same as on 14 | as on 15 | Full Disk Access is a list behind a button of Privacy & Security and warns first; Accessibility is a list with "Details" |
| The password for them | a sheet of System Settings | as on 13 | the same | as on 15 | in System Settings too |
| System extension | Privacy & Security, "Allow" beside "System software from application “X” was blocked from loading." | as on 13 | a sheet of Login Items & Extensions for each kind of extension; a link opens it directly | as on 15 | the same as on 15 |
| Its switch | none, so there is no way back | as on 13; neither Extensions nor Login Items has the extension | in the row of the extension; looked for in the sheet only, because the login items behind it can have the same names | as on 15 | the same; it has no identifier and no press action, so it is found by the name before it and clicked |
| The password for it | a sheet of System Settings | as on 13 | a window of SecurityAgent | as on 15 | the same as on 15 |
| The end | `systemextensionsctl list` says `activated enabled` | as on 13 | the same; switched off it says `activated disabled` | as on 15 | the same as on 15 |
| Network filter, first time | the question "“X” Would Like to Filter Network Content"; Accessibility sees it | as on 13 | the same | as on 15 | the same |
| Network filter, later | Network, Filters, the menu in its row; the password in SecurityAgent | as on 13 | the same | as on 15 | the same |

Whether a network filter is on is read from `/Library/Preferences/com.apple.networkextension.plist`.

**What gets the password.** Any program can open a window of SecurityAgent, and the password with Return would grant what it wants. So the password goes only into System Settings itself, or into a question that `SettingsGuide.questions` knows word for word for this very permission. With any other one open the call ends, quotes it, and presses nothing. Keys and clicks are sent only while System Settings is in front.

**One at a time.** While a call runs, input, element actions, typing of credentials and a second permission are refused with `permission_running`. Commands, copies and looking go on.

**Names.** Lists and questions of macOS show nothing but the name. Two applications in /Applications with one name, or two rows with one name, are an error. An application and its own extension may share a name (LuLu); when both are in the list of Full Disk Access this is an error too, and when only one is, nothing tells which of them it is.

**The path of the application** is set in the panel through Accessibility, not typed: keys are those of the US keyboard, and a name may be in any alphabet.

**After a new build.** macOS gives a permission to what fulfils a requirement on the signature. Without a certificate that is one build only: the switch may stay on for the next one, which has no permission. The runner notes in the VM (`defaults read com.machscout.viyvm.permissions`) which requirement it gave the permission to. When the build has another one, it removes the entry with `tccutil reset` for this application alone and gives the permission anew. If the entry can't be removed, that is an error.

**Another version of macOS** needs an entry in `SettingsGuide.all`, one more case where it does something in a new way, and its number in `PermissionRequest.systems`, which ViyTest and the unit tests go by. It gets there only after a full live check.

## Checked

`viy-e2e permissions <image>` on a copy of `ventura-13.6-tools-ax`, `macos-14.6.1-v1-tools-ax`, `macos-15.6.1-v1-tools-ax`, `macos-26.6.2-v1-tools-ax` and `macos-27.3.1-v1-tools-ax`, one after the other. An application (Probe) reads a protected file and asks whether it is trusted; LuLu 4.6.0 has the extension and the filter. All runs passed from beginning to end on 2026-12-25: 13.6, 26.6.2 and 27.3.1 first, 14.6.1 and 15.6.1 with later code, which adds macOS 14 and the other changes made by then:

|  | 13.6 | 14.6.1 | 15.6.1 | 26.6.2 | 27.3.1 |
|---|---|---|---|---|---|
| Without a password nothing is touched and the error says so | yes | yes | yes | yes | yes |
| Full Disk Access and Accessibility: given, taken away, given again; the application itself confirms it | yes | yes | yes | yes | yes |
| Again after each of two new builds signed without a certificate | yes | yes | yes | yes | yes |
| Asked for a second time: "Nothing to do" | yes | yes | yes | yes | yes |
| Extension and filter that nobody has asked for: `permission_not_asked` | yes | yes | yes | yes | yes |
| Extension of LuLu | yes | yes | yes, also off and on again | yes, also off and on again | yes, also off and on again |
| Taking an extension back | refused, there is no switch | refused, there is no switch | yes | yes | yes |
| Network filter of LuLu: on, off, on again | yes | yes | yes | yes | yes |
| Full Disk Access of LuLu's extension | yes | yes | yes | yes | yes |
| Another program asks for an administrator: left alone, its text is in the error, no password typed | yes | yes | yes | yes | yes |
| A click during the call is refused at once, reading goes on | yes | yes | yes | yes | yes |
| `vm_permission` through a real `viy mcp` on standard input and output | yes | yes | yes | yes | yes |
| An application with a Cyrillic name: Full Disk Access given and taken away | yes | yes | yes | yes | yes |

One call took 5 to 40 s. The guest tools of `ventura-13.6-tools-ax` are too old for identifiers; the check updates them in its copy. One earlier full run on 27.3.1 stopped because the replaced Probe did not open at the first try; the check now tries again for 15 s. Another one stopped after the path was in the panel: System Settings showed no elements for more than 3 s, and the step gave up. It now waits up to 30 s for the state of the panel, and a unit test has this case.

Not checked live: `vm.grant` and `vm.revoke` of ViyTest on a VM (they call the same method), a real Developer ID application after a new build.

By unit tests: the steps against a made-up System Settings of each version, twice in each direction, after new builds, with a missing and a wrong password; the list of `systemextensionsctl`; the filter's file; the note with an in-memory store; the command and the tool.

## Text for the README

> ### Permissions
>
> What only a person can allow in System Settings takes one command:
>
> ```
> viy grant vm full_disk_access com.example.MyApp
> viy grant vm accessibility com.example.MyApp --revoke
> viy grant vm system_extension com.example.MyApp    # after the application has asked for it
> viy grant vm network_filter com.example.MyApp      # after its extension runs
> ```
>
> The application has to be in `/Applications`, and the password of the VM's user in the credentials (`viy credentials set macos:<image>`). After a new build run it again. Known for macOS 13, 14, 15, 26 and 27.
