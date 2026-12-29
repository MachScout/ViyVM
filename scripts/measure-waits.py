#!/usr/bin/env python3
"""The same work in TextEdit through `viy mcp`, as an agent did it before and as it can do it now. No model takes part.

    scripts/measure-waits.py <viy> <image with Accessibility> [rounds]

look:  what the journals of agents show: a click, a pause of 1.5 s, a picture to find the next place.
blind: every place is known beforehand, one call with a pause of 1.5 s after each step.
wait:  one call, clicks by element, waits for conditions.
"""
import json, statistics, subprocess, sys, time

viy, image, rounds = sys.argv[1], sys.argv[2], int(sys.argv[3]) if len(sys.argv) > 3 else 5
vm = "test-measure"


class Agent:
    def __init__(self):
        self.p = subprocess.Popen([viy, "mcp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        self.n = 0
        self.ask("initialize", {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "measure", "version": "1"}})
        self.send({"jsonrpc": "2.0", "method": "notifications/initialized"})
        self.count()

    def count(self): self.calls = self.chars = self.pictures = 0

    def send(self, m): self.p.stdin.write(json.dumps(m) + "\n"); self.p.stdin.flush()

    def ask(self, method, params):
        self.n += 1
        self.send({"jsonrpc": "2.0", "id": self.n, "method": method, "params": params})
        for line in self.p.stdout:
            m = json.loads(line)
            if m.get("id") == self.n:
                if "error" in m: sys.exit(f"{method}: {m['error']}")
                return m["result"]
        sys.exit("viy mcp ended")

    def tool(self, name, /, counted=True, may_fail=False, **a):
        r = self.ask("tools/call", {"name": name, "arguments": a})
        text = "\n".join(c["text"] for c in r["content"] if c["type"] == "text")
        if r.get("isError") and not may_fail: raise RuntimeError(f"{name} {a}: {text}")
        if counted:
            self.calls += 1; self.chars += len(text) + len(json.dumps(a)); self.pictures += sum(c["type"] == "image" for c in r["content"])
        return text


agent = Agent()
el = lambda role, name=None, **k: {"action": "click", "element": {"role": role, **({"name": name} if name else {}), **k}}
key = lambda k: {"action": "key", "keys": k}
typed = lambda t: {"action": "type", "text": t}
pause = {"action": "wait", "ms": 1500}
until = lambda **c: {"action": "wait", "for": c}
hidden = 0.0


def place(target):
    """Where an agent would see it on the picture. Not counted: the model does this by looking."""
    global hidden
    began = time.time()
    out = agent.tool("vm_input", counted=False, vm=vm, actions=[{**target, "action": "move"}])
    x, y, w, h = [float(v) for v in out.split("\n")[1].rsplit(" ", 2)[-2].split(",") + out.split("\n")[1].rsplit(" ", 1)[-1].split("×")]
    hidden += time.time() - began
    return x + w / 2, y + h / 2


def steps(n):
    return [el("TextArea"), typed(f"Round {n}"), el("MenuBarItem", "Format", scope="menu_bar"), el("MenuItem", "Wrap to Page"),
            el("MenuBarItem", "File", scope="menu_bar"), el("MenuItem", "Save…"), key("cmd+a"), typed(f"round{n}"), key("cmd+shift+h"), el("Button", "Save")]


def open_(): agent.tool("vm_exec", vm=vm, command=["/usr/bin/open", "-a", "TextEdit"])
def look(): agent.tool("vm_screenshot", vm=vm)


places = {}
def by_looking(n):
    open_(); agent.tool("vm_input", vm=vm, actions=[pause, key("cmd+n"), pause]); look()
    batch = []
    for i, s in enumerate(steps(n)):
        if "element" in s:
            if batch: agent.tool("vm_input", vm=vm, actions=batch + [pause]); look(); batch = []
            x, y = places[i] = place(s)
            batch = [{"action": "click", "x": x, "y": y}]
            if s["element"]["role"] != "TextArea": batch.append(pause)
        else: batch.append(s)
    agent.tool("vm_input", vm=vm, actions=batch); look()


def blind(n):
    open_()
    todo = [pause, key("cmd+n"), pause]
    for i, s in enumerate(steps(n)):
        if "element" in s: todo += [{"action": "click", "x": places[i][0], "y": places[i][1]}, pause]
        else: todo.append(s)
    agent.tool("vm_input", vm=vm, actions=todo); look()


def by_waiting(n):
    open_()
    s = steps(n)
    s.insert(6, until(kind="element", role="TextField", value="Untitled"))
    agent.tool("vm_input", vm=vm, actions=[until(kind="app", app="TextEdit", active=True), key("cmd+n")] + s + [until(kind="window", title=f"round{n}"), until(kind="still")]); look()


def shell(c): return agent.tool("vm_exec", counted=False, vm=vm, command=["/bin/sh", "-c", c])


agent.tool("vm_clone", source=image, name=vm)
rows = {}
try:
    agent.tool("vm_start", vm=vm)
    n = 0
    for r in range(rounds + 1):
        for way in (by_looking, blind, by_waiting):
            n += 1; hidden = 0.0; agent.count(); began = time.time()
            problem = ""
            try: way(n)
            except RuntimeError as e: problem = str(e)[:300]
            took = time.time() - began - hidden
            good = f"Round {n}" in shell(f"cat ~/round{n}.rtf 2>/dev/null; true")
            # The first round only warms the caches of the fresh clone.
            print(f"{'warm-up' if r == 0 else r}\t{way.__name__}\t{took:.1f} s\t{agent.calls} calls\t{agent.pictures} pictures\t{agent.chars} chars\t{'ok' if good else 'WRONG'} {problem}", flush=True)
            if r: rows.setdefault(way.__name__, []).append((took, agent.calls, agent.pictures, agent.chars, good))
            shell("pkill -9 -x TextEdit; rm -f ~/round*.rtf; sleep 2")
    for way, v in rows.items():
        t = [x[0] for x in v]
        print(f"{way}: {statistics.median(t):.1f} s ({min(t):.1f}–{max(t):.1f}), {v[0][1]} calls, {v[0][2]} pictures, {statistics.median(x[3] for x in v):.0f} chars, right {sum(x[4] for x in v)} of {len(v)}")
finally:
    agent.tool("vm_stop", counted=False, may_fail=True, vm=vm, force=True)
    print(agent.tool("vm_delete", counted=False, may_fail=True, vm=vm))
