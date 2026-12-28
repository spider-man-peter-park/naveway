#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
archive_only=false
if [[ "${1:-}" == --archive-only ]]; then
    archive_only=true
    shift
fi
output="${1:-build}"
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
codesign --verify --strict "$staged_app"
"$contents/MacOS/Naveway" --verify-resources
if [[ "$archive_only" == true ]]; then
    scripts/archive-app.sh "$output" "$staged_app"
    exit 0
fi
if [[ -d "$output/Naveway.app" ]]; then mv "$output/Naveway.app" "$stage/previous.app"; fi
if ! mv "$staged_app" "$output/Naveway.app"; then
    if [[ -d "$stage/previous.app" ]]; then mv "$stage/previous.app" "$output/Naveway.app"; fi
    exit 1
fi
echo "$output/Naveway.app"
