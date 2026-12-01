#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift build --build-system native -c release --product Naveway
bin="$(swift build --build-system native -c release --show-bin-path)"
mkdir -p build
stage="$(mktemp -d "$PWD/build/package.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
contents="$stage/Naveway.app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources"
install -m 755 "$bin/Naveway" "$contents/MacOS/Naveway"
install -m 644 Packaging/Info.plist "$contents/Info.plist"
for name in AppIcon.icns Mark.png MenuBarTemplate.png MenuBarTemplate@2x.png; do
    install -m 644 "Brand/Exports/$name" "$contents/Resources/$name"
done
install -m 644 Packaging/Naveway.sdef LICENSE Brand/palette.json Packaging/go-smc-LICENSE.txt Packaging/CodexMeter-LICENSE.txt "$contents/Resources/"
for locale in en zh-Hans; do
    mkdir -p "$contents/Resources/$locale.lproj"
    install -m 644 "Packaging/Localization/$locale.lproj/Localizable.strings" "$contents/Resources/$locale.lproj/"
done
# CodexMeterCore checks the packaged resource directory before its SwiftPM fallback.
ditto "$bin/CodexMeter_CodexMeterCore.bundle" "$contents/Resources/CodexMeter_CodexMeterCore.bundle"
ditto "$bin/Naveway_BobPluginBuiltins.bundle" "$contents/Resources/Naveway_BobPluginBuiltins.bundle"
python3 scripts/package-service-plugins.py "$contents/Resources/ServicePlugins"
ditto "$bin/Naveway_Naveway.bundle" "$contents/Resources/Naveway_Naveway.bundle"
scripts/package-document-viewer.sh "$contents/Resources/RichMarkdown"
codesign --force --sign - "$stage/Naveway.app"
codesign --verify --strict "$stage/Naveway.app"
"$contents/MacOS/Naveway" --verify-resources
if [[ -d build/Naveway.app ]]; then mv build/Naveway.app "$stage/previous.app"; fi
if ! mv "$stage/Naveway.app" build/Naveway.app; then
    if [[ -d "$stage/previous.app" ]]; then mv "$stage/previous.app" build/Naveway.app; fi
    exit 1
fi
echo "$PWD/build/Naveway.app"
