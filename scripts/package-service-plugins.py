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
    info = json.loads(manifest.read_text())
    identifier = info["identifier"]
    files = {"info.json": manifest, "main.js": folder / "main.js", "service.js": source / "shared/service.js"}
    main = files["main.js"].read_text()
    qwen_mt = 'require("./qwen-mt")' in main
    tencent_image = 'require("./tencent-image")' in main
    tencent_cloud = tencent_image or 'require("./tencent-cloud")' in main
    volcengine = 'require("./volcengine")' in main
    local_model = 'require("./local-model")' in main
    if any(option["identifier"] == "promptMode" for option in info.get("options", [])):
        files["model-prompt.js"] = source / "shared/model-prompt.js"
        files["model-generation.js"] = source / "shared/model-generation.js"
    if 'require("./thinking")' in main:
        files["thinking.js"] = source / "shared/thinking.js"
    if 'require("./model-response")' in main:
        files["model-response.js"] = source / "shared/model-response.js"
    if qwen_mt:
        files["qwen-mt.js"] = source / "shared/qwen-mt.js"
    if qwen_mt or local_model or 'require("./chat-completion")' in main:
        files["chat-completion.js"] = source / "shared/chat-completion.js"
    if local_model:
        files["local-model.js"] = source / "shared/local-model.js"
    if tencent_cloud:
        files["tencent-cloud.js"] = source / "shared/tencent-cloud.js"
    if tencent_image:
        files["tencent-image.js"] = source / "shared/tencent-image.js"
    if volcengine:
        files["volcengine.js"] = source / "shared/volcengine.js"
    if tencent_cloud or volcengine or 'require("./crypto-js")' in main:
        files["crypto-js.js"] = source / "vendor/crypto-js.js"
        files["crypto-js-LICENSE.txt"] = source / "vendor/LICENSE"
    with zipfile.ZipFile(destination / (identifier + ".bobplugin"), "w") as package:
        for name, path in files.items():
            info = zipfile.ZipInfo(name, (2026, 1, 1, 0, 0, 0))
            info.external_attr = 0o100644 << 16
            package.writestr(info, path.read_bytes(), compress_type=zipfile.ZIP_DEFLATED)
