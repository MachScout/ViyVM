# Permissions

What only a person can allow in System Settings takes one command:

```bash
viy grant demo full_disk_access com.example.MyApp
```

```bash
viy grant demo accessibility com.example.MyApp --revoke
```

```bash
viy grant demo full_disk_access guest-tools
```

- `full_disk_access` and `accessibility`: any application that macOS knows, also one of its own, such as `com.apple.Safari` or
  `com.apple.Terminal`. One that is not in `/Applications` is known after it was opened once.
- `full_disk_access` for `guest-tools`: the commands of `viy exec` and copies read and change everything, without questions of macOS. See
  [Guest tools](guest-tools.md#files-that-macos-guards).
- `system_extension`: after the application has asked for it. macOS 13 and 14 have no way to take it back.
- `network_filter`: the answer to the question whether the application may filter the network; its extension has to run.

ViyVM goes through System Settings as a person does, so the VM keeps the usual protection of macOS: nothing is written into its
databases. Known for macOS 13, 14, 15, 26 and 27; the guest tools need Accessibility.

The password of the VM's user has to be among the [accounts](accounts.md): `viy credentials set macos:<image> --field password`.
`viy clone` and `viy start` say when it is missing. After a new build of the application run the command again: macOS gives a
permission to one build when there is no certificate. The lists of System Settings show nothing but a name, so an entry that is there but off is
removed and made anew. When one of the same name stays, another application has it, or yours has asked again: quit it and look at the
list. While a permission is being changed, clicks and keys of others are refused with `permission_running`; and when another program asks
for the password meanwhile, that question is left alone and told.
