#!/bin/bash
set -euo pipefail
signing_identity="${NAVEWAY_SIGNING_IDENTITY:-}"
signing_options=(--force)
if [[ -z "$signing_identity" ]]; then
    local_signer="$HOME/Library/Application Support/Naveway Local Signing/identity.sha1"
    if [[ -f "$local_signer" ]]; then
        IFS= read -r signing_identity < "$local_signer"
        if [[ ! "$signing_identity" =~ ^[0-9A-F]{40}$ ]]; then
            echo "Naveway's saved local signing identity is invalid." >&2
            exit 1
        fi
        signing_options+=(--timestamp=none)
    else
        signing_identity=-
    fi
fi
codesign "${signing_options[@]}" --sign "$signing_identity" "$1"
