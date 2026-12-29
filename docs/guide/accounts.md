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
the setup key of the account: ViyVM makes the code, and it goes into any text field, because sites ask for it in ordinary ones.

ViyVM looks at the focus before each key. When it goes to another element, the typing ends with the outcome `interrupted`, and some
characters may already be in the old field. When the application does not answer for a moment, ViyVM waits up to a second without
pressing anything and goes on only in the very same field.

## Where an account may go

A password field alone says nothing about who reads it: any page can have one. So say where an account belongs:

```bash
viy credentials set shop --site login.example.com --site '*.example.org'
viy credentials set shop --app com.example.Shop
viy credentials set shop --anywhere                 # as before
```

- A site is the scheme, name and port of the page around the field. `login.example.com` means `https`; a site without encryption is
  written with it, such as `http://localhost:8080`. `*.example.org` means all names under it, not `example.org` itself. In a frame the
  site of the frame counts, not the one of the page around it.
- Sites work only in Safari, in a VM with [Accessibility](guest-tools.md) for the guest tools. Of other browsers it was not proven that they
  tell the address of every frame, so there an account with sites is refused.
- With `--app` alone for a browser, every page in it is allowed.
- When the application or the site can't be read, it counts as wrong: `wrong_place`, and nothing is typed. The login and the codes of such an
  account are held back too.
- [Building an image](images.md) types the password by itself, so it refuses an account with any of this, or with `--confirm`.
- An account without any of this goes everywhere, as those from ViyVM 0.1.0 do.

`viy credentials set shop --confirm` asks you for Touch ID or the password of this Mac each time that the account is typed, whoever wants it:
an agent, a program with a shell, a test, or ViyVM itself. Tests that nobody watches can't use such an account.

A change that lets an account go to more places than before, or takes `--confirm` away, asks for Touch ID or your password too, also with
`viy credentials import`.

### Fields that may be visible

If you keep a code or a PIN in a field of its own, allow that field alone. The password of the account stays out of ordinary fields:

```bash
viy credentials set shop --visible-field code
```

In a VM without guest tools that is not enough, because nobody sees there which field it is.

`--allow-visible` opens them for the whole account, for example for a password in a terminal.

### What this does not stop

The guest tools in the VM tell where the focus is. Whoever is root there, or controls the guest tools or Safari, can tell a wrong
application or address, and can read whatever is typed anyway. The rule protects against a wrong page in a VM that is sound, not against a
VM that is taken over. A page of the right site can also be changed from inside the VM, by its `hosts` file and an own certificate. So give a VM
only accounts whose loss does not hurt.

A password field shows a dot for each character. Screenshots and films show how many there are, and the agent that you let look sees it
too. ViyVM does not cover them: what the guest tools say about a field comes later than the picture, and a cover that is missing now and
then would only seem to help. Use long passwords, so that their length tells nothing.

## VMs without guest tools

A VM without [guest tools](guest-tools.md) can't tell which field has the focus, and a password in a wrong field is there for all to see. So
passwords are typed there only for accounts for which a person has allowed it:

```bash
viy credentials set onedrive --allow-unchecked
```

Click the field first and look at the screen before and after: for about ten seconds after macOS has started, clicks may have no effect,
and then the text goes nowhere or into another field. The answer says `checked: false`. Logins and one-time codes need no permission, and from the
window of the VM a person can type any account after a question. An account with `--app` or `--site` is typed there only by a person.

In the application: *Window → Passwords*. Accounts are added, changed, renamed and deleted there. A value is shown or copied only
after Touch ID or the password of this Mac, as with `viy credentials show`; a copied one leaves the clipboard after a minute.

## The user of a VM

It is the account `macos:<image>`, made when the image is built. You can also [choose the user](images.md#the-user) before that. `macos` alone means the user of this VM, for agents too. For an image
with a user of your own, save the password once; [permissions](permissions.md) and [updates of macOS](updates.md) need it:

```bash
viy credentials set macos:<image> --field password
```

ViyVM reminds you of a missing password once for each image, not for every copy or start, and never with `--json`. What needs the password says so at that moment.

`viy credentials list` and *Passwords* show which images and VMs use an account. Deleting a VM or an image leaves the account in the Keychain,
and `viy delete` says whether something else still uses it, or how to remove it. `viy credentials remove` refuses while something uses the
account, and for the user of a VM also while a disk with VMs is not connected; `--force` removes it all the same.

## Good to know

- Without a [rule](policy.md) any agent that is connected may type any account into any VM. Keep only accounts for tests here.
- The Keychain items are open to the signature of `viy`. A build without a Developer ID certificate can't use them.
