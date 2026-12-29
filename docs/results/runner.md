# Runner: results

Stage 1 of the [plan](../plans/2026-12-23-first-version.md). Date: 2026-12-23. Host: macOS 27.4, M1 Pro. Guest: Ventura 13.6, model v1.

| Check | Result |
|---|---|
| Clone | 0.02 s |
| From `viy start` to the desktop | 10–14 s, also with two VMs at the same time |
| `viy-e2e smoke`: clone, start, TextEdit, the typed text is seen on the screen, shutdown, deletion | 3 of 3 in a row, the host was locked before the run began |
| `viy-e2e input`: every character of the US keyboard, scrolling both ways, context menu, dragging a window, a part of the screen | passed |
| `viy-e2e pair`: two v1 VMs with one ECID at the same time, the UDID in the guest, a third VM refused | passed |
| Main source of the screen (`layer`) | up to 1 s at first, then about 0.1 s per command |
| Fallback source (`window`), host unlocked | works, matches the main one without an offset |
| Runner killed with `kill -9` | `viy list` shows `failed`, the VM can be started again |
| Shutdown without guest tools, through the dialog | works; if an application holds an unsaved document, an error comes back |

**Checked later, in [stage 2](guest-tools.md):** the host's display asleep; `viy show` and `viy hide` run without errors; a second VM with model v2 is refused.

## Findings

- The first text recognition by a new program takes 30–55 s: the system prepares the model. After that it takes 0.2–0.3 s. Any change of the program repeats the preparation, so recognition lives in a program of its own, `viy-ocr`, which hardly ever changes. The runner warms it up during its start.
- In a fresh clone Spotlight indexes the disk again and shows web suggestions instead of applications. The image builder has to wait until the indexing has ended.
- Recognition garbles unusual words ("ViyVM" → "Viy.V.M"), so ordinary words and numbers are better for conditions.
- `VZFileHandleSerialPortAttachment` does not accept `FileHandle.nullDevice`; it needs an opened `/dev/null`.

To repeat: `scripts/build.sh`, then `VIY_HOME=… build/viy-e2e smoke | input | pair`.
