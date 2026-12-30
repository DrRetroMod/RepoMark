#!/bin/zsh
# Makes RepoMark's own signing certificate, once, in ~/.config/repomark. It names only "RepoMark".
# Signing every version with it lets macOS keep Full Disk Access when the app updates.
# Back that folder up: updates signed with a different certificate or key won't install.
set -e
umask 077
dir=~/.config/repomark
[[ -e $dir/signing.keychain-db ]] && { echo "Already made in $dir"; exit 0; }
mkdir -p "$dir"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
openssl=/usr/bin/openssl
$openssl rand -hex 24 > "$dir/signing.password"
cat > "$tmp/cert.conf" <<'C'
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = RepoMark
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
C
$openssl req -x509 -newkey rsa:3072 -nodes -days 7300 -config "$tmp/cert.conf" -keyout "$tmp/key.pem" -out "$dir/signing.cer.pem" 2>/dev/null
$openssl pkcs12 -export -name RepoMark -inkey "$tmp/key.pem" -in "$dir/signing.cer.pem" -out "$dir/signing.p12" -passout "file:$dir/signing.password"
password=$(<"$dir/signing.password") keychain="$dir/signing.keychain-db"
security create-keychain -p "$password" "$keychain"
security set-keychain-settings "$keychain"   # no auto-lock timeout
security unlock-keychain -p "$password" "$keychain"
security import "$dir/signing.p12" -k "$keychain" -P "$password" -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple: -s -k "$password" "$keychain" >/dev/null 2>&1
echo "Made RepoMark's signing certificate in $dir"
