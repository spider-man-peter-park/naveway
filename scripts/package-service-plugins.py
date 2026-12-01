#!/usr/bin/env python3
"""Build reproducible, inspectable .bobplugin ZIPs alongside the app's other resources."""
import json
import sys
import zipfile
from pathlib import Path

source = Path(__file__).resolve().parents[1] / "Integrations" / "ServicePlugins"
destination = Path(sys.argv[1])
destination.mkdir(parents=True, exist_ok=True)
for manifest in sorted(source.glob("*/info.json")):
    folder = manifest.parent
    identifier = json.loads(manifest.read_text())["identifier"]
    files = {"info.json": manifest, "main.js": folder / "main.js", "service.js": source / "shared/service.js"}
    if 'require("./crypto-js")' in files["main.js"].read_text():
        files["crypto-js.js"] = source / "vendor/crypto-js.js"
        files["crypto-js-LICENSE.txt"] = source / "vendor/LICENSE"
    with zipfile.ZipFile(destination / (identifier + ".bobplugin"), "w") as package:
        for name, path in files.items():
            info = zipfile.ZipInfo(name, (2026, 1, 1, 0, 0, 0))
            info.external_attr = 0o100644 << 16
            package.writestr(info, path.read_bytes(), compress_type=zipfile.ZIP_DEFLATED)
