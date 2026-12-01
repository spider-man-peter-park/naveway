#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

# Standalone Command Line Tools ship Swift Testing separately from their SDK.
swift_bin="$(xcrun --find swiftc)"
plugins="$(dirname "$swift_bin")/../lib/swift/host/plugins/testing"
frameworks="$(xcode-select -p)/Library/Developer/Frameworks"
flags=(--build-system native --disable-xctest --enable-swift-testing)
if [[ -d "$plugins" ]]; then
    flags+=(-Xswiftc -plugin-path -Xswiftc "$plugins")
fi
if [[ -d "$frameworks/Testing.framework" ]]; then
    flags+=(-Xswiftc -F -Xswiftc "$frameworks" -Xlinker -F -Xlinker "$frameworks" -Xlinker -rpath -Xlinker "$frameworks")
fi
exec swift test "${flags[@]}" "$@"
