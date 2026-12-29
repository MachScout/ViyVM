# What ViyTest and viytest have in common

Both libraries look for elements themselves, so the same rules are written in Swift and in Python. These files keep them alike:

- `cases.json`: what is on the screen, and what a test does with it. Also pairs of texts, lines of the report, and trees of elements
  that nobody would design, with labels, menus and windows in every place, and conditions, languages, changes of the system and results of commands.
- `answers.json`: what comes of it, one line each. ViyTest writes this file, nobody else.
- `questions.json`: what `viytest` asks the hidden command `viy test-machine ask`, with its answers. There ViyCore answers, with the code that
  ViyTest uses too: about versions of an application, updates, and expectations of the system.

The unit tests of both read them: `Host/Tests/ViyTestTests/SampleTests.swift`, `Host/Tests/ViyCLITests/TestMachineTests.swift` and
`Python/tests/test_samples.py`. When one of them
behaves otherwise, its tests fail. A new mark to look for elements by, a new event or a new permission in Swift fails them too, until
Python knows it.

To change a rule, change ViyTest, add a case that shows it, and write the answers anew:

```bash
VIY_RECORD_SAMPLES=1 swift test --package-path Host --filter 'SampleTests|theQuestionsOfPython'
```

Read the difference in `answers.json` and `questions.json`, then change `viytest` until its tests pass.

Python alone has regular expressions. A condition of the test, `where:`, is not here, because it is code.

One difference is known and left: `ViyTest` finds か in が when the voiced mark is written as a character of its own.
