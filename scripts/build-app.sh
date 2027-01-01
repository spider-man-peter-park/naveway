#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mode=build
case "${1:-}" in
    --archive-only|--verify-update|--update-existing) mode="${1#--}"; shift ;;
esac
if [[ $# -gt 1 || "${1:-}" == -* ]]; then
    echo "Usage: $0 [--archive-only|--verify-update|--update-existing] [output-directory]" >&2
    exit 64
fi
output="${1:-build}"
if [[ "$mode" == verify-update || "$mode" == update-existing ]]; then
    if [[ ! -d "$output/Naveway.app" || -L "$output/Naveway.app" ]]; then
        echo "No installed Naveway app at $output/Naveway.app." >&2
        exit 1
    fi
fi
mkdir -p "$output"
output="$(cd "$output" && pwd)"
swift build --build-system native -c release --product Naveway
bin="$(swift build --build-system native -c release --show-bin-path)"
stage="$(mktemp -d "$output/package.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
# Launch Services registers .app bundles even when the executable only checks resources.
staged_app="$stage/Naveway.verify"
contents="$staged_app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources"
install -m 755 "$bin/Naveway" "$contents/MacOS/Naveway"
install -m 644 Packaging/Info.plist "$contents/Info.plist"
for name in AppIcon.icns Mark.png MenuBarTemplate.png MenuBarTemplate@2x.png; do
    install -m 644 "Brand/Exports/$name" "$contents/Resources/$name"
done
install -m 644 Packaging/Naveway.sdef LICENSE Brand/palette.json Packaging/go-smc-LICENSE.txt Packaging/CodexMeter-LICENSE.txt "$contents/Resources/"
for locale in en zh-Hans; do
    mkdir -p "$contents/Resources/$locale.lproj"
    install -m 644 "Packaging/Localization/$locale.lproj/Localizable.strings" \
        "Packaging/Localization/$locale.lproj/InfoPlist.strings" \
        "Packaging/Localization/$locale.lproj/ServicesMenu.strings" "$contents/Resources/$locale.lproj/"
done
# CodexMeterCore checks the packaged resource directory before its SwiftPM fallback.
ditto "$bin/CodexMeter_CodexMeterCore.bundle" "$contents/Resources/CodexMeter_CodexMeterCore.bundle"
ditto "$bin/Naveway_BobPluginBuiltins.bundle" "$contents/Resources/Naveway_BobPluginBuiltins.bundle"
python3 scripts/package-service-plugins.py "$contents/Resources/ServicePlugins"
ditto "$bin/Naveway_Naveway.bundle" "$contents/Resources/Naveway_Naveway.bundle"
scripts/package-document-viewer.sh "$contents/Resources/RichMarkdown"
scripts/sign-local.sh "$staged_app"
if [[ "$mode" == archive-only ]]; then
    codesign --verify --strict "$staged_app"
    "$contents/MacOS/Naveway" --verify-resources
    scripts/archive-app.sh "$output" "$staged_app"
    exit 0
fi
python3 -B - "$staged_app" "$mode" <<'PY'
from pathlib import Path
import runpy
import subprocess
import sys

try:
    runpy.run_path("scripts/install-app.py")["finish_build"](Path(sys.argv[1]), sys.argv[2])
except (OSError, ValueError, subprocess.CalledProcessError) as error:
    sys.exit(f"Naveway build: {error}")
PY
