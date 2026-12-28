#!/bin/bash
set -euo pipefail

if [[ $# -gt 1 || ( $# -eq 1 && "$1" != --copy && "$1" != --workspace && "$1" != --bounds && "$1" != --pixels && "$1" != --scroll ) ]]; then
    echo "Usage: $0 [--copy|--workspace|--bounds|--pixels|--scroll]" >&2
    exit 64
fi

root="$(cd "$(dirname "$0")/.." && pwd -P)"
app="$root/build/Naveway.app"
if [[ ! -x "$app/Contents/MacOS/Naveway" ]]; then
    echo "No installed Naveway app at $app" >&2
    exit 1
fi

# A direct call from a shell can preflight the terminal's grant instead of Naveway's.
out="$(mktemp -d "${TMPDIR:-/tmp}/naveway-capture.XXXXXXXX")"
trap 'rm -f "$out/report.json" "$out/error.log"; rmdir "$out"' EXIT
/usr/bin/open -n -g -j -W --stdout "$out/report.json" --stderr "$out/error.log" "$app" --args --diagnose-capture "$@"
if [[ ! -s "$out/report.json" ]]; then
    echo "Naveway returned no capture report." >&2
    if [[ -s "$out/error.log" ]]; then cat "$out/error.log" >&2; fi
    exit 1
fi
cat "$out/report.json"
