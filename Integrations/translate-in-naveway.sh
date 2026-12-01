#!/bin/bash
# @raycast.schemaVersion 1
# @raycast.title Translate in Naveway
# @raycast.mode silent
# @raycast.packageName Naveway
# @raycast.argument1 {"type":"text","placeholder":"Text to translate"}
# @raycast.description Opens the Apple translation panel in Naveway.

set -euo pipefail
/usr/bin/osascript -l JavaScript - "$@" <<'JXA'
ObjC.import("AppKit");

function run(args) {
    if (args.length !== 1 || !args[0].trim()) {
        throw new Error("Enter text to translate.");
    }
    const text = encodeURIComponent(args[0]);
    const bytes = text.match(/%[0-9A-F]{2}|[^%]/g).length;
    if (bytes > 16384) {
        throw new Error("The input exceeds the Naveway translation limit.");
    }
    const target = $.NSURL.URLWithString("naveway://translate?text=" + text);
    if (!$.NSWorkspace.sharedWorkspace.openURL(target)) {
        throw new Error("Install and open Naveway to register its translation action.");
    }
}
JXA
