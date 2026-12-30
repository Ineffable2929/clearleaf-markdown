"""Copy the rendered icons into the iPad and iPhone asset catalogs."""
from pathlib import Path
import json
import shutil

root = Path(__file__).resolve().parents[1]
info = {"author": "xcode", "version": 1}
for platform in ("iPhone", "iPad"):
    catalog = root / platform / "Assets.xcassets"
    icons = catalog / "AppIcon.appiconset"
    icons.mkdir(parents=True, exist_ok=True)
    (catalog / "Contents.json").write_text(json.dumps({"info": info}, indent=2))
    images = []
    for suffix, appearance in (("", None), ("-dark", "dark"), ("-tinted", "tinted")):
        filename = "AppIcon" + suffix + "-1024.png"
        shutil.copyfile(root / "SharedAssets" / filename, icons / filename)
        entry = {"filename": filename, "idiom": "universal", "platform": "ios", "size": "1024x1024"}
        if appearance:
            entry["appearances"] = [{"appearance": "luminosity", "value": appearance}]
        images.append(entry)
    (icons / "Contents.json").write_text(json.dumps({"images": images, "info": info}, indent=2))
print("Copied the icons into both asset catalogs.")
