# Updates of applications: what was found out

2026-12-25. All of it on a Mac with macOS 27.4, without a VM. How it is used: [the guide](../guide/app-updates.md).

## Sparkle

Read in the sources of Sparkle 2 (branch `2.x`) and 1.27.1, then tried with the framework 2.5.2 in a small application.

- It takes only `http` and `https`: the downloader and the parser of the feed both refuse `file://`.
- `SUFeedURL` from the user defaults counts more than the one in Info.plist, and arguments of the start are such defaults:
  `-SUFeedURL http://localhost:…/appcast.xml` works and leaves nothing in the settings. An address that the delegate of the application
  gives counts more than both.
- The feed itself needs no signature, unless the application has `SURequireSignedFeed`. The archive needs `sparkle:edSignature`, made
  with the private key that belongs to `SUPublicEDKey` of the old version. A test has no such key, so it gets the signature ready-made.
- Without `SUPublicEDKey` the feed has to be `https`, and the certificate of Apple decides. A test can't serve that.
- An update may not lose `SUPublicEDKey`, and `CFBundleVersion` has to grow.
- App Transport Security: an application without any exception in Info.plist may load `http://localhost` and `http://127.0.0.1`; another
  server over http was refused with error -1022 in the same run.
- The whole way was tried: the old version had an address in Info.plist that does not exist, was started with the argument, read the feed
  that `SparkleUpdate` writes from the Apache of macOS, checked the signature, and was replaced by the new version when it quit.

Why the server is in the VM: from this Mac it would need an open port and the firewall's consent, and from macOS 15 on the application
in the VM would be asked whether it may find devices on the local network. Apache is a part of macOS and runs as the user.

## Signatures

- `codesign -s - -r='designated => identifier "…"'` gives an application without a certificate a requirement that all its versions
  meet. So the examples can show an update that keeps its permissions. A plain ad-hoc signature names the hash of one build.

## Archives

- `hdiutil create` and `attach` took 5 to 37 s under heavy load, `makehybrid` 0.1 s, because it mounts nothing: the unit tests use it.
- Both `isencrypted` and `imageinfo` tell in advance that a disk image would ask for a password or show a licence.
- `skipDescendants` of a file enumerator, called after a file and not a folder, leaves out the folder that comes next.

## Not seen in a VM yet

- That a permission given to one version is there for the next one with the same requirement, and gone with another signature.
- Replacing an application in `/Applications` while it runs, and one that a package has put there: macOS protects applications of
  others from changes (App Management).
- `systemextensionsctl list` and `codesign` as root and outside of the session of the user.
- `NSRunningApplication.terminate` from a command in the VM: that macOS asks nobody. On this Mac it worked.
- What `defaults export` says on macOS 13 to 15 for an application without settings; on 27.4 it is an empty list. For an application in a
  sandbox it was not tried.
- Sparkle, Apache and http to `localhost` on macOS 13 to 26.
