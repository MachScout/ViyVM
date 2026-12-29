# Security

ViyVM is before version 1. No person has reviewed its security as a whole. Before the first release an AI model went through the code; its serious
findings are fixed, except for what is named below. Many small ones are still open, and the audit was not complete.

The application, `viy` and the MCP server run on your Mac, which may be a personal one. Set [rules](docs/guide/policy.md) before an agent is
connected, and save only accounts that it may use. The guest tools are only for the inside of a VM and never for your Mac.

What is known and not solved yet:

- Without [rules](docs/guide/policy.md) the MCP server has no limits and asks for no confirmation. An agent that is connected can run commands
  as root in a VM, copy files between the VM and this Mac with your rights, and type any saved account into any VM.
- Building an Xcode project with `vm_debug_run` runs what the project says on this Mac. The person is asked first, but nobody looks into the
  project, and the answer "always" holds also after it has changed.
- The rules keep an agent from doing something by mistake. They are no wall: agents and people are told apart by the name that a client gives
  itself, and an agent with a shell on this Mac can run `viy`, which has no rules.
- The socket of a running VM is open to every program of the same user.
- The guest tools give the host full control of the VM. With Accessibility on macOS 27 they may use the whole system there.
- On macOS 13 a program in the VM that calls itself "System Extensions" can pass for macOS when `viy grant` types the password of the VM's
  user. Use a password there that is used nowhere else.
- `viy grant` finds the entry of a system extension in Full Disk Access by its name, so another one of the same name could get the permission.
- In a VM without guest tools ViyVM can't see where a password goes. A person has to allow that for each account; a password in a wrong
  field can be read from the screen.
- What is on the screen of a VM can try to mislead an agent that reads it.

## Reporting

Please report a security problem privately: *Security → Report a vulnerability* in this repository. Don't open a public issue for it.
