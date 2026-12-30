#!/bin/zsh
# Builds "RepoMark.app" in this folder. "./build.sh test" runs the tests.
# "./build.sh release" makes RepoMark.zip to share: for Apple and Intel Macs, without your certificate,
# because a development certificate contains your email address.
set -e
cd "${0:A:h}"
if [[ $1 == test ]]; then
  tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
  swiftc Sources/BookmarkStore.swift Sources/GitHub.swift Sources/Helper.swift Sources/SafariGuard.swift Sources/SignIn.swift Tests/main.swift -o "$tmp/tests"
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
<key>CFBundleShortVersionString</key><string>0.0.1</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
P
# The identifier stays "local.github-bookmarks" (the first name) so existing permissions and settings carry over.
# A real signing identity lets macOS remember the Full Disk Access permission across rebuilds.
identity=$(security find-identity -v -p codesigning | awk '/Apple Development|Developer ID Application/ {print $2; exit}')
# "runtime" (hardened runtime) stops other programs injecting code into the app.
[[ $1 == release ]] && identity=
codesign --force --options runtime --sign "${identity:--}" "$app"
codesign --verify --strict "$app"
if [[ $1 == release ]]; then
  strip -x "$app/Contents/MacOS/RepoMark" && codesign --force --options runtime --sign - "$app"
  ditto -c -k --norsrc --noextattr --keepParent "$app" RepoMark.zip
  echo "Built $PWD/RepoMark.zip"
  exit
fi
rm -rf "$final"
mv "$app" "$final"
echo "Built $PWD/$final"
