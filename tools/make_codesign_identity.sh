#!/bin/zsh
# Creates Camknob's self-signed code-signing identity, once, outside the repo:
#   ~/.config/runtuck/camknob-codesign/  (cert, key, a private keychain and its password)
# Signing every release with the same certificate lets macOS keep Camknob's Camera permission across updates
# (an ad-hoc signature changes with every build). No admin password: the identity lives in its own keychain and is
# never added to the system trust settings. Never commit anything from that folder.
set -euo pipefail
dir=~/.config/runtuck/camknob-codesign
if [[ -e "$dir/signing.keychain-db" ]]; then echo "$dir already exists; not replacing it." >&2; exit 1; fi
mkdir -p "$dir"; chmod 700 "$dir"; cd "$dir"
cat > cert.cnf <<CNF
[req]
distinguished_name=dn
x509_extensions=ext
prompt=no
[dn]
CN=runtuck Camknob
[ext]
basicConstraints=critical,CA:false
keyUsage=critical,digitalSignature
extendedKeyUsage=critical,codeSigning
CNF
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -keyout key.pem -out cert.pem -days 7300 -config cert.cnf 2>/dev/null
chmod 600 key.pem
pass=$(/usr/bin/openssl rand -hex 16)
print -rn -- "$pass" > keychain.pass; chmod 600 keychain.pass
CK_PASS="$pass" /usr/bin/openssl pkcs12 -export -inkey key.pem -in cert.pem -out id.p12 -passout env:CK_PASS -name "runtuck Camknob"
chmod 600 id.p12
old=(${(f)"$(security list-keychains -d user | tr -d '"' | sed 's/^ *//')"})
security create-keychain -p "$pass" "$dir/signing.keychain-db"
security set-keychain-settings "$dir/signing.keychain-db"
security unlock-keychain -p "$pass" "$dir/signing.keychain-db"
security import id.p12 -k "$dir/signing.keychain-db" -P "$pass" -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$pass" "$dir/signing.keychain-db" >/dev/null
security list-keychains -d user -s "${old[@]}"
echo "Identity SHA-1: $(/usr/bin/openssl x509 -in cert.pem -noout -fingerprint -sha1 | sed 's/.*=//; s/://g')"
