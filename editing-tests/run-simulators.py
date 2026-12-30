#!/usr/bin/env python3
"""Test the iPad and iPhone apps in temporary simulators.

    zsh iPad/build.sh && python3 editing-tests/run-simulators.py iPad
    zsh iPhone/build.sh && python3 editing-tests/run-simulators.py iPhone

Each run creates its own simulator, uses made-up documents, and deletes the simulator
at the end. It never touches a real device or your other simulators. Reports and
pictures go to build/test-results.
"""
from pathlib import Path
import json
import plistlib
import shutil
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "build" / "test-results"
READER_FLAGS = [
    "bookmarkReopen", "cancelPreservesDocument", "documentJavaScriptDisabled", "mtimeUnchanged",
    "noSiblingHTML", "rejectInvalidUTF8", "rejectWrongExtension", "resizedTextReflows", "themeReopen",
]


def command(*args, check=True):
    result = subprocess.run(args, capture_output=True, text=True)
    if check and result.returncode != 0:
        raise RuntimeError(" ".join(args) + "\n" + result.stderr)
    return result.stdout.strip()


def sim(*args, check=True):
    return command("xcrun", "simctl", *args, check=check)


def create_simulator(platform):
    """Create a simulator on the newest installed iOS that supports this kind of device."""
    runtimes = [r for r in json.loads(sim("list", "runtimes", "--json"))["runtimes"]
                if r["isAvailable"] and r.get("platform", "iOS") == "iOS"]
    runtimes.sort(key=lambda r: [int(n) for n in r["version"].split(".")], reverse=True)
    for runtime in runtimes:
        for device in runtime.get("supportedDeviceTypes", []):
            if device.get("productFamily") == platform:
                name = "Clearleaf test " + platform
                return sim("create", name, device["identifier"], runtime["identifier"])
    raise RuntimeError("No installed iOS simulator supports " + platform + ". Add one in Xcode, Settings, Components.")


def run_case(device, bundle, argument, folder, report):
    sim("terminate", device, bundle, check=False)
    started = time.time()
    sim("launch", device, bundle, argument)
    evidence = Path(sim("get_app_container", device, bundle, "data")) / "Documents" / folder
    path = evidence / report
    deadline = time.monotonic() + 120
    while time.monotonic() < deadline:
        if path.exists() and path.stat().st_mtime >= started:
            data = json.loads(path.read_text())
            if data.get("error") or data.get("completed"):
                return evidence, data
        time.sleep(1)
    raise RuntimeError(f"{bundle} {argument}: no finished report after 120 seconds")


def all_true(data):
    if isinstance(data, dict):
        return all(all_true(v) for v in data.values())
    if isinstance(data, list):
        return all(all_true(v) for v in data)
    return data is not False


def require(ok, detail):
    if not ok:
        raise RuntimeError("FAILED: " + json.dumps(detail, indent=1, default=str))


def install(device, platform, bundle):
    """Install a copy of the built app under a test-only bundle id."""
    source = ROOT / platform / "build" / "iphonesimulator" / "Clearleaf.app"
    if not source.exists():
        raise RuntimeError(f"Build it first: zsh {platform}/build.sh")
    with tempfile.TemporaryDirectory(prefix="clearleaf-test-") as folder:
        stage = Path(folder) / "Clearleaf.app"
        shutil.copytree(source, stage)
        info = stage / "Info.plist"
        metadata = plistlib.loads(info.read_bytes())
        metadata["CFBundleIdentifier"] = bundle
        info.write_bytes(plistlib.dumps(metadata))
        command("codesign", "--force", "--sign", "-", str(stage))
        sim("install", device, str(stage))


def test(platform, device):
    results = OUT / platform
    shutil.rmtree(results, ignore_errors=True)

    bundle = "com.example.clearleaf.editor-test." + platform.lower()
    install(device, platform, bundle)
    evidence, data = run_case(device, bundle, "--editing-test", "Editing evidence", "results.json")
    shutil.copytree(evidence, results / "editing")
    require(data.get("completed") and all_true(data), data)
    print(platform, "editing: passed", flush=True)
    evidence, data = run_case(device, bundle, "--restore-test", "Editing evidence", "restore-results.json")
    require(data.get("recoveredDirtyDraft") is True, data)
    print(platform, "draft recovery after relaunch: passed", flush=True)

    bundle = "com.example.clearleaf.reader-test." + platform.lower()
    install(device, platform, bundle)
    evidence, data = run_case(device, bundle, "--self-test", "Test evidence", "results.json")
    shutil.copytree(evidence, results / "reader")
    require(data.get("completed") and data.get("beforeSHA256") == data.get("afterSHA256"), data)
    require(all(data.get(flag) is True for flag in READER_FLAGS) and all_true(data["themes"]), data)
    dom = data["dom"]
    require(dom["resourceRequests"] == 0 and not dom["attack"] and dom["unsafe"] == 0, dom)
    print(platform, "reading, safety and themes: passed", flush=True)


def main():
    platforms = sys.argv[1:] or ["iPhone", "iPad"]
    if any(p not in ("iPhone", "iPad") for p in platforms):
        sys.exit("Use: run-simulators.py [iPhone] [iPad]")
    for platform in platforms:
        device = create_simulator(platform)
        try:
            sim("bootstatus", device, "-b")
            test(platform, device)
        finally:
            sim("shutdown", device, check=False)
            sim("delete", device, check=False)
    print("All simulator tests passed.")


if __name__ == "__main__":
    main()
