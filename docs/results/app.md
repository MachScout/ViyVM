# ViyVM.app: results

Date: 2026-12-23. Design: `docs/design/2026-12-23-app.md`, section 9.

| Criterion | State |
|---|---|
| 1. Create, start, stop, copy, make an image, delete | the model behind the window: a test with a real VM on 13.6; nobody has checked the buttons with a mouse |
| 2. Closing the window and quitting don't switch VMs off | yes, 13.6 and 27 |
| 3. While the window only watches, the Mac's input does not reach the guest | yes, with synthetic events; not checked with a real mouse and keyboard |
| 4. While a person has control, the agent gets `person_in_control`, then works on | yes |
| 5. The screenshot and the coordinates are the same at different window sizes | yes; the fallback source of screenshots: on 13.6 |
| 6. A VM that somebody else started is shown within 2 s | yes: in the background the list is read every 1.5 s |
| 7. The Keychain from the bundle without new prompts | **not checked**, needs the owner's consent |
| 8. The `viy-e2e` scenarios with the programs from the bundle | yes, 13.6 and 27 |

Not checked: the name of the VM in the Dock and in Cmd+Tab; Control–Option–Escape while system shortcuts go to the VM.
