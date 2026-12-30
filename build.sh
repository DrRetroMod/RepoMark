#!/bin/zsh
# Builds "RepoMark.app" in this folder. "./build.sh test" runs the tests.
# "./build.sh release" makes RepoMark.zip to share: for Apple and Intel Macs, with the signature the
# updater checks (RepoMark.zip.sig). It needs RepoMark's own certificate and key: see Tools/make-signing.sh.
set -e
cd "${0:A:h}"
if [[ $1 == test ]]; then
  tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
  swiftc Sources/BookmarkStore.swift Sources/GitHub.swift Sources/Helper.swift Sources/SafariGuard.swift Sources/SignIn.swift Sources/Update.swift Tests/main.swift -o "$tmp/tests"
  "$tmp/tests" ${2:+"$2"}
  exit
fi
final="RepoMark.app"
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT   # build aside, so a running copy is never changed mid-run
app="$work/RepoMark.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Art/AppIcon.icns Art/menubar.svg "$app/Contents/Resources/"
archs=($(uname -m)); [[ $1 == release ]] && archs=(arm64 x86_64)
jobs=()
for arch in $archs; do
  swiftc -O -parse-as-library -target $arch-apple-macosx14.0 Sources/*.swift -o "$work/$arch" &
  jobs+=($!)
done
for job in $jobs; do wait $job; done
lipo -create ${archs/#/$work/} -output "$app/Contents/MacOS/RepoMark"
cat > "$app/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>RepoMark</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>LSUIElement</key><true/>
<key>CFBundleIdentifier</key><string>local.github-bookmarks</string>
<key>CFBundleName</key><string>RepoMark</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.0.3</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
P
# The identifier stays "local.github-bookmarks" (the first name) so existing permissions and settings carry over.
strip -x "$app/Contents/MacOS/RepoMark"
# Signing with the same certificate every time lets macOS keep Full Disk Access when the app changes.
# RepoMark's own certificate names only "RepoMark". Others building it get their own, or none.
signing=~/.config/repomark
if [[ -f $signing/signing.keychain-db ]]; then
  security unlock-keychain -p "$(<$signing/signing.password)" "$signing/signing.keychain-db"
  identity=$(/usr/bin/openssl x509 -in "$signing/signing.cer.pem" -noout -fingerprint -sha1 | cut -d= -f2 | tr -d :)
  signopts=(--keychain "$signing/signing.keychain-db")
elif [[ $1 == release ]]; then
  echo "A release needs RepoMark's certificate in $signing"; exit 1
else
  identity=$(security find-identity -v -p codesigning | awk '/Apple Development|Developer ID Application/ {print $2; exit}')
  signopts=()
fi
# "runtime" (hardened runtime) stops other programs injecting code into the app.
codesign --force --options runtime $signopts --sign "${identity:--}" "$app"
codesign --verify --strict "$app"
if [[ $1 == release ]]; then
  ditto -c -k --norsrc --noextattr --keepParent "$app" RepoMark.zip
  swift Tools/sign-update.swift RepoMark.zip
  echo "Built $PWD/RepoMark.zip and RepoMark.zip.sig"
  exit
fi
rm -rf "$final"
mv "$app" "$final"
echo "Built $PWD/$final"
