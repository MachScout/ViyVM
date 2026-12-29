#!/usr/bin/env python3
"""Rules of the repository that a program can check: scripts/check-repo.py

Everything on master becomes public, so this runs before every push to it (.githooks/pre-push) and before a release.
Words that must not become public but should not be written here either (names of other projects, of machines) go into
.git/info/private-words, one regular expression per line. That file is never a part of the repository.
"""
import getpass, json, plistlib, re, subprocess, sys
from pathlib import Path

root = Path(__file__).resolve().parent.parent
bad = []


def git(*a): return subprocess.run(["git", "-C", str(root), *a], capture_output=True, text=True, check=True).stdout


files = [root / f for f in git("ls-files", "-co", "--exclude-standard", "-z").split("\0") if f]
texts = {}
for f in files:
    if f.is_symlink() or not f.is_file(): continue
    if f.stat().st_size > 3_000_000: bad.append(f"{f.relative_to(root)}: larger than 3 MB")
    try: texts[str(f.relative_to(root))] = f.read_text(encoding="utf-8")
    except UnicodeDecodeError: pass

# English everywhere. The interface has a translation, and one test types letters that the US keyboard does not have.
translated = {"Host/Sources/ViyCore/Words.swift", "Host/Sources/ViyCore/Words+Updates.swift", "Host/Sources/ViyCore/Words+Policy.swift", "Host/Sources/ViyCore/Words+Network.swift", "Host/Sources/ViyVMApp/SettingsView.swift", "Host/Tests/ViyCoreTests/SpeechTests.swift"}
private = [rf"/Users/{re.escape(getpass.getuser())}\b", r"BEGIN [A-Z ]*PRIVATE KEY", r"\bgh[pousr]_[A-Za-z0-9]{30,}", r"\bsk-[A-Za-z0-9-]{30,}", r"\bAKIA[0-9A-Z]{16}\b"]
extra = Path(git("rev-parse", "--path-format=absolute", "--git-common-dir").strip()) / "info/private-words"
if extra.exists(): private += [w for w in extra.read_text().splitlines() if w.strip() and not w.startswith("#")]
for name, text in texts.items():
    for i, line in enumerate(text.splitlines(), 1):
        if name not in translated and re.search("[\u0400-\u04FF]", line): bad.append(f"{name}:{i}: not in English")
        for p in private:
            if re.search(p, line) and name != "scripts/check-repo.py": bad.append(f"{name}:{i}: private: {p}")

# One version in all places.
def plist(p): return plistlib.loads((root / p).read_bytes())["CFBundleShortVersionString"]
def swift(p, word): return re.search(word + r' = "([^"]+)"', texts[p])[1]
versions = {"Host/Install/App.plist": plist("Host/Install/App.plist"), "Host/Install/Runner.plist": plist("Host/Install/Runner.plist"), "Guest/Install/Info.plist": plist("Guest/Install/Info.plist"),
            "viyVersion": swift("Host/Sources/ViyCore/VMClient.swift", "viyVersion"), "guestToolsVersion": swift("Guest/Sources/ViyGuestCore/ViyGuestCore.swift", "guestToolsVersion"), "viytest": swift("Python/viytest/_version.py", "__version__")}
if len(set(versions.values())) != 1: bad.append(f"different versions: {versions}")
version = versions["viyVersion"]
if f"## {version} " not in texts["CHANGELOG.md"]: bad.append(f"CHANGELOG.md: nothing about {version}")

# The libraries inside the programs are named with their versions.
pins = {p["identity"]: p["state"].get("version") for p in json.loads(texts["Host/Package.resolved"])["pins"]}
for name in ["swift-argument-parser", "swift-system", "swift-log", "swift-crypto", "swift-sdk", "yams"]:
    if f"{name} {pins.get(name)} " not in texts["THIRD_PARTY_NOTICES.txt"]: bad.append(f"THIRD_PARTY_NOTICES.txt: {name} is {pins.get(name)} now")


def headings(text):
    seen, out = {}, set()
    for line in re.sub(r"^```.*?^```", "", text, flags=re.S | re.M).splitlines():
        if m := re.match(r"#{1,6}\s+(.*)", line):
            a = re.sub(r"[^\w\- ]", "", re.sub(r"\[([^\]]*)\]\([^)]*\)", r"\1", m[1]).strip().lower()).replace(" ", "-")
            n = seen.get(a, 0); seen[a] = n + 1; out.add(f"{a}-{n}" if n else a)
    return out


# Links between the documents.
for name, text in texts.items():
    if not name.endswith(".md"): continue
    text = re.sub(r"```.*?```", "", text, flags=re.S)
    for link in re.findall(r"\]\(([^)\s]+)\)", text) + re.findall(r'(?:src|srcset|href)="([^"]+)"', text):
        if re.match(r"[a-z]+:", link): continue
        path, _, part = link.partition("#")
        to = ((root / name).parent / path).resolve() if path else root / name
        if not to.exists(): bad.append(f"{name}: no file {link}")
        elif part and to.suffix == ".md" and part not in headings(to.read_text(encoding="utf-8")): bad.append(f"{name}: no heading {link}")

for line in bad: print(line)
print(f"{len(files)} files, version {version}: " + ("all right" if not bad else f"{len(bad)} problems"))
sys.exit(1 if bad else 0)
