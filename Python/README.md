# viytest

UI tests of macOS applications, written in Python with pytest. The test runs on this Mac, the application under test in a macOS VM of
[ViyVM](https://github.com/MachScout/ViyVM).

```python
import viytest

@viytest.vm("sequoia")
class TestMyApp:
    def test_saves(self, vm):
        vm.install("build/MyApp.app")
        window = vm.launch("com.example.app").window(id="main")
        window.text_field(id="name").type("Alice")
        window.button(id="save").click()
        window.element(id="status").expect(value="saved")
```

It needs ViyVM.app of the same version, Python 3.9 or newer, and pytest. The guide is
[docs/guide/python-tests.md](https://github.com/MachScout/ViyVM/blob/master/docs/guide/python-tests.md).
