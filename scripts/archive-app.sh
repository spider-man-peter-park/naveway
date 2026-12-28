#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"
output="$(cd "${1:-build}" && pwd)"
app="${2:-$output/Naveway.app}"
if [[ ! -d "$app" || -L "$app" ]]; then
  echo "Build Naveway.app first." >&2
  exit 1
fi
for path in "$output/Naveway.dmg" "$output/Naveway.zip"; do
  if [[ -L "$path" || ( -e "$path" && ! -f "$path" ) ]]; then
    echo "Expected a regular file path for $path" >&2
    exit 1
  fi
done

work="$(mktemp -d "$output/.archive.XXXXXX")"
trap 'rm -rf "$work"' EXIT
zip="$work/Naveway.zip"
extraction="$work/extracted"
archive_source="$app"
if [[ "${app##*/}" != Naveway.app ]]; then
  # The ZIP uses the standard app name and the source stays a verification bundle.
  archive_source="$work/Naveway.app"
  ditto "$app" "$archive_source"
fi
ditto -c -k --sequesterRsrc --keepParent "$archive_source" "$zip"
if [[ "$archive_source" != "$app" ]]; then mv "$archive_source" "$work/Packed.verify"; fi
unzip -tq "$zip"
ditto -x -k "$zip" "$extraction"

# Keep the extracted bundle out of Launch Services while checking its resources.
extracted="$extraction/Naveway.verify"
mv "$extraction/Naveway.app" "$extracted"
plist="$extracted/Contents/Info.plist"
executable="$extracted/Contents/MacOS/Naveway"
[[ "$(plutil -extract CFBundleIdentifier raw -o - "$plist")" == "io.github.spider-man-peter-park.naveway" ]]
[[ "$(plutil -extract CFBundleExecutable raw -o - "$plist")" == "Naveway" && -x "$executable" ]]
version="$(plutil -extract CFBundleShortVersionString raw -o - "$plist")"
build="$(plutil -extract CFBundleVersion raw -o - "$plist")"
[[ -n "$version" && -n "$build" ]]
diff -qr "$app" "$extracted"
codesign --verify --deep --strict --verbose=2 "$extracted"
(cd "$extraction" && "$executable" --verify-resources)
# Use the verified ZIP payload for the installer. Never launch the mounted copy.
dmg="$work/Naveway.dmg"
python3 -EsB scripts/package-dmg.py "$extracted" "$dmg"

# Leave the prior pair in place until both artifacts have passed their checks.
mv -f "$dmg" "$output/Naveway.dmg"
mv -f "$zip" "$output/Naveway.zip"
echo "Naveway $version ($build)"
shasum -a 256 "$output/Naveway.dmg" "$output/Naveway.zip"
