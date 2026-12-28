#!/bin/bash
set -euo pipefail
umask 077

name="Naveway Local Development"
config="$HOME/Library/Application Support/Naveway Local Signing"
selection="$config/identity.sha1"
login="$(/usr/bin/security login-keychain | sed -E 's/^[[:space:]]*"//; s/"$//')"
[[ -f "$login" ]] || { echo "Could not find the macOS login keychain." >&2; exit 1; }

mkdir -p "$config"
lock="$config/.setup-lock"
mkdir "$lock" || { echo "Local Naveway signing setup is already in progress." >&2; exit 1; }
trap 'rm -f "$lock/identity.sha1"; rmdir "$lock"' EXIT

matching_identity() {
    /usr/bin/security find-identity -p codesigning "$login" | awk -v name="$name" '
        index($0, "\"" name "\"") && !found[$2]++ { print $2 }
    '
}

identity="$(matching_identity)"
if [[ -f "$selection" ]]; then
    IFS= read -r selected < "$selection"
    if [[ ! "$selected" =~ ^[0-9A-F]{40}$ ]] || ! /usr/bin/grep -Fxq "$selected" <<< "$identity"; then
        echo "The saved Naveway signing identity is unavailable in the login keychain." >&2
        exit 1
    fi
    echo "Naveway's existing local signing identity is ready."
    exit 0
fi

if [[ -z "$identity" ]]; then
    work="$(mktemp -d "${TMPDIR:-/tmp}/naveway-local-signing.XXXXXX")"
    trap 'rm -rf "$work"; rm -f "$lock/identity.sha1"; rmdir "$lock"' EXIT
    cat > "$work/certificate.conf" <<'CONF'
[req]
prompt = no
distinguished_name = subject
x509_extensions = code_signing
[subject]
CN = Naveway Local Development
[code_signing]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CONF
    if ! openssl req -new -x509 -newkey rsa:3072 -nodes -days 3650 -sha256 \
        -config "$work/certificate.conf" -keyout "$work/key.pem" -out "$work/cert.pem" 2>"$work/openssl.log"; then
        cat "$work/openssl.log" >&2
        exit 1
    fi
    export NAVEWAY_SIGNING_WRAP_PASSWORD="$(openssl rand -hex 24)"
    openssl pkcs12 -export -inkey "$work/key.pem" -in "$work/cert.pem" -out "$work/identity.p12" \
        -passout env:NAVEWAY_SIGNING_WRAP_PASSWORD
    /usr/bin/security import "$work/identity.p12" -k "$login" -f pkcs12 -x \
        -P "$NAVEWAY_SIGNING_WRAP_PASSWORD" -T /usr/bin/codesign
    unset NAVEWAY_SIGNING_WRAP_PASSWORD
    identity="$(matching_identity)"
fi

if [[ ! "$identity" =~ ^[0-9A-F]{40}$ ]]; then
    echo "Could not select one Naveway local signing identity." >&2
    exit 1
fi
printf '%s\n' "$identity" > "$lock/identity.sha1"
mv "$lock/identity.sha1" "$selection"
echo "Naveway's local signing identity is ready."
