# Contributing

ViyVM is in active development and changes a lot, so **pull requests are not accepted for now**. They will be closed without a review.

Bug reports and feature requests are welcome: [open an issue](https://github.com/MachScout/ViyVM/issues/new/choose). They are read and
answered as time allows.

A good bug report has:

- the version of ViyVM (`viy --version`), of macOS on the Mac and in the VM;
- what you did, what you expected and what happened;
- the message of the error. `viy events <vm>` and the file `run.log` in the folder of the VM often help too. Look through them before you
  attach them: they may hold names of your files and windows.

Something that lets an agent or a VM do more than it should goes to [SECURITY.md](SECURITY.md) instead.

The code is under the [MIT license](LICENSE): you may use, change and sell it, also in closed products, as long as the copyright notice
stays. How it is built: [docs/development.md](docs/development.md).
