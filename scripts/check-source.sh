#!/bin/sh
# Fast checks available to cloud editors before macOS CI runs.
set -eu
cd "$(dirname "$0")/.."
swift package dump-package > /dev/null
find Sources Tests -name '*.swift' -exec swiftc -frontend -parse {} +
