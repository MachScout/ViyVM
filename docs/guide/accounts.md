# Accounts

ViyVM types logins and passwords into a VM itself. An agent or a test only names the account; it never gets the value.

```bash
viy credentials set onedrive
```

asks for the values and keeps them in the Keychain of this Mac.

```bash
viy type-credential demo onedrive password
```

types one into the field that has the focus. The host sends it through the virtual keyboard: the value is not in the answer, in the
log or in the guest tools. Passwords only go into password fields, unless the account allows visible ones. One-time codes work too, from
the setup key of the account.

A VM without [guest tools](guest-tools.md) can't tell which field has the focus, and a password in a wrong field is there for all to see. So
passwords are typed there only for accounts for which a person has allowed it:

```bash
viy credentials set onedrive --allow-unchecked
```

Click the field first and look at the screen before and after: for about ten seconds after macOS has started, clicks may have no effect,
and then the text goes nowhere or into another field. The answer says `checked: false`. Logins and one-time codes need no permission, and from the
window of the VM a person can type any account after a question.

In the application: *Window → Passwords*. Accounts are added, changed, renamed and deleted there. A value is shown or copied only
after Touch ID or the password of this Mac, as with `viy credentials show`; a copied one leaves the clipboard after a minute.

## The user of a VM

It is the account `macos:<image>`, made when the image is built. `macos` alone means the user of this VM, for agents too. For an image
with a user of your own, save the password once; [permissions](permissions.md) and [updates of macOS](updates.md) need it:

```bash
viy credentials set macos:<image> --field password
```

## Good to know

- Without a [rule](policy.md) any agent that is connected may type any account into any VM. Keep only accounts for tests here.
- The Keychain items are open to the signature of `viy`. A build without a Developer ID certificate can't use them.
