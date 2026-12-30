#!/usr/bin/env python3
"""Fast checks that need no simulator and never open the app.

    python3 tests/quick-checks.py

1. Files the three apps share are identical.
2. The repository still has placeholders where your own signing details would go.
3. The Markdown renderer passes its tests (needs Node).
4. The Mac app and the file-safety tests compile.
"""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import os
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SKIP = {".git", ".module-cache", "build", "Clearleaf.app", "__pycache__"}
SAME = [
    ["vendor/marked/marked.umd.js", "iPad/Resources/marked.umd.js", "iPhone/Resources/marked.umd.js"],
    ["vendor/marked/LICENSE.md", "iPad/Resources/Marked-LICENSE.md", "iPhone/Resources/Marked-LICENSE.md"],
    ["Sources/render.js", "iPad/Resources/render.js", "iPhone/Resources/render.js"],
    ["Sources/Theme.swift", "iPad/Sources/Theme.swift", "iPhone/Sources/Theme.swift"],
    ["iPad/Sources/Editing.swift", "iPhone/Sources/Editing.swift"],
    ["iPad/Sources/Renderer.swift", "iPhone/Sources/Renderer.swift"],
    ["tests/Reading sample.md", "iPad/Resources/Reading sample.md", "iPhone/Resources/Reading sample.md"],
]
# Things that belong to one person's machine or Apple account, never in the repository.
PERSONAL = {
    "a home folder path": re.compile(r"/(?:Users|home)/[A-Za-z0-9._-]+/"),
    "a signing team": re.compile(r"DEVELOPMENT_TEAM\"? = \"?[A-Z0-9]{10}\b"),
    "a device or simulator ID": re.compile(r"\b[0-9A-F]{8}-(?:[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}|[0-9A-F]{16})\b"),
    "an email address": re.compile(r"\b[\w.+-]+@[\w-]+\.(?:com|net|org|io|me)\b"),
}
failures = []


def check(name, ok, detail=""):
    print(("PASS: " if ok else "FAIL: ") + name + (("\n" + detail) if detail and not ok else ""), flush=True)
    if not ok:
        failures.append(name)


def run(*args):
    result = subprocess.run(args, cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    return result.returncode == 0, result.stdout[-4000:]


def main():
    for group in SAME:
        contents = {(ROOT / name).read_bytes() for name in group}
        check("same in every app: " + Path(group[0]).name, len(contents) == 1, ", ".join(group))

    found = []
    for folder, folders, files in os.walk(ROOT):
        folders[:] = [f for f in folders if f not in SKIP]
        for name in files:
            if name in SKIP:  # in a git worktree, .git is a file
                continue
            path = Path(folder) / name
            text = path.read_bytes().decode("utf-8", "ignore")
            found += [f"{path.relative_to(ROOT)}: {what}" for what, pattern in PERSONAL.items() if pattern.search(text)]
    check("no personal paths, devices, emails or signing teams", not found, "\n".join(found))

    for platform in ("iPad", "iPhone"):
        project = (ROOT / platform / "Clearleaf.xcodeproj" / "project.pbxproj").read_text()
        check(platform + " project uses the placeholder bundle id",
              project.count('"com.example.clearleaf.' + platform.lower() + '"') == 2)

    node = shutil.which("node") or shutil.which("node", path="/opt/homebrew/bin:/usr/local/bin")
    check("Node is installed", node is not None, "Install Node to run the renderer tests.")
    if node:
        check("Markdown renderer", *run(node, "tests/parser-test.cjs"))

    mac = sorted(str(p) for p in (ROOT / "Sources").glob("*.swift"))
    editing = str(ROOT / "iPad/Sources/Editing.swift")
    with tempfile.TemporaryDirectory() as work:
        swiftc = ["xcrun", "swiftc", "-typecheck", "-module-cache-path", os.path.join(work, "cache")]
        with ThreadPoolExecutor(2) as pool:
            app = pool.submit(run, *swiftc, *mac, editing)
            tests = pool.submit(run, *swiftc, "-parse-as-library", editing, str(ROOT / "editing-tests/main.swift"))
        check("Mac app compiles", *app.result())
        check("file-safety tests compile", *tests.result())

    print("All quick checks passed." if not failures else f"{len(failures)} failed.")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
