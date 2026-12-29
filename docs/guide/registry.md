# Registry

A registry is a server that keeps images, so that several Macs use the same ones. Any registry that follows the OCI distribution
protocol will do. This guide sets up [zot](https://zotregistry.dev), one program on Linux; it was tried with version 2.1.24.

```bash
viy registry login registry.lan
```

```bash
viy image push sequoia registry.lan/macos/sequoia:15.6
```

On another Mac, after the same login:

```bash
viy image pull registry.lan/macos/sequoia:15.6 && viy clone sequoia-15.6 demo
```

## Good to know

- **Only the difference is sent.** The disk is cut into pieces of 64 MB, each packed. What the registry has is not sent again, also when it
  belongs to another image there. A pull takes equal pieces from a similar image on the Mac, and on APFS they share their place with it.
  An interrupted push or pull goes on when it is started again. `viy doctor` tells how much room an interrupted pull takes.
- **Everything is checked** by its SHA-256. An image appears whole or not at all.
- **Names.** `macos/sequoia:15.6` is called `sequoia-15.6` on the Mac; `--name` gives another one. When the tag means another image now, a
  pull asks for `--replace` or `--name`. VMs made from the old image stay, and the new one keeps the [rules for agents](policy.md) that
  the old one had on this Mac.
- **Exactly this image.** A tag can be moved, a digest can't: `viy image pull registry.lan/macos/sequoia@sha256:…`. Push and pull print it,
  and `viy image list --json` shows it later.
- **The UDID stays,** as with a clone: with the [v1 model](images.md#hardware-model-and-udid-for-signing) one device in the profile covers
  the VMs of all Macs.
- **What does not go along:** a saved state, which works only on its Mac; shared folders; rules for agents, so an image that is new on a Mac
  has none there; and the password of the user. It is in the Keychain of the Mac that built the image. `viy image pull` says so and gives the
  command that saves it here.
- **Not an image of [`viy image ready`](saved-start.md):** it is there for its saved state, so a push refuses it. Push the image that it was
  made from, and make it ready on each Mac.
- **What does go along:** everything on the disk. An account that somebody logged in to and a key that lies there reach everybody who may
  pull. Push images that were made by a script, not VMs that a person worked in.
- **For your own Macs.** macOS is under Apple's license: keep the registry in your own network.
- The layout is the one of Tart: Tart 2.43.0 pulled an image that ViyVM had pushed. The other way was not tried yet. Images of Tart have no
  guest tools, and only those with a raw disk can be pulled.
- **Memory.** With pieces of 64 MB a push or a pull takes up to about 2 GB, with bigger pieces more.

`--piece` changes the size of the pieces. Images share only pieces of the same size, so choose it once.

## Setting up zot

On Linux, for example in a container of Proxmox. Give it a disk with room: an image takes about as much as macOS uses on its disk, less the
packing, and each next version what has changed.

`/etc/zot/config.json`:

```json
{
  "distSpecVersion": "1.1.1",
  "storage": { "rootDirectory": "/srv/zot", "dedupe": true, "gc": true, "gcDelay": "24h", "gcInterval": "24h" },
  "http": {
    "address": "0.0.0.0",
    "port": "443",
    "tls": { "cert": "/etc/zot/server.crt", "key": "/etc/zot/server.key" },
    "auth": { "htpasswd": { "path": "/etc/zot/htpasswd" }, "failDelay": 1 },
    "accessControl": {
      "repositories": {
        "**": {
          "policies": [
            { "users": ["builder"], "actions": ["read", "create", "update", "delete"] },
            { "users": ["runner"], "actions": ["read"] }
          ]
        }
      }
    }
  }
}
```

```bash
htpasswd -Bc /etc/zot/htpasswd builder
```

```bash
htpasswd -B /etc/zot/htpasswd runner
```

```bash
zot verify /etc/zot/config.json && zot serve /etc/zot/config.json
```

- The Macs log in as `runner`, which can only read; `builder` is for the Mac that makes images.
- macOS has to trust the certificate. With an authority of your own, add its certificate to the System keychain of each Mac.
- `gcDelay` is how long pieces wait for their image: longer than your slowest push.
- A proxy in front of zot must let requests of 64 MB through.
- `--insecure` uses HTTP. Everybody in the network can read the password then, so it is only for trying on one machine.

## In scripts

```bash
printf %s "$PASSWORD" | viy registry login registry.lan --user runner
```

Without the Keychain, as with a build that is not signed, three variables take the place of the login: `VIY_REGISTRY` with the address,
`VIY_REGISTRY_USER` and `VIY_REGISTRY_PASSWORD`. They are used only for that registry.
