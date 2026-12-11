#!/bin/zsh
# Builds dist/Slim.app with the engines packed inside, signs it for this Mac and installs it in /Applications.
# Usage: scripts/build-app.sh [--no-install]
set -euo pipefail
here="${0:A:h}"; root="${here:h}"
cd "$root"
id="local.slim.app"
app="dist/Slim.app"
target="/Applications/Slim.app"

[[ -x Vendor/bin/ffmpeg && -x Vendor/bin/ffprobe && -x Vendor/bin/mutool ]] || "$here/bundle-engines.sh"

swift build -c release --product SlimApp
bin="$(swift build -c release --show-bin-path)"

rm -rf "$app" dist/AppIcon.iconset
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin/SlimApp" "$app/Contents/MacOS/Slim"
cp "$here/Info.plist" "$app/Contents/Info.plist"
# bin and lib stay side by side: the engines look for their libraries in ../lib.
cp -R Vendor/bin Vendor/lib "$app/Contents/Resources/"
swift "$here/make-icon.swift" dist/AppIcon.iconset
iconutil -c icns dist/AppIcon.iconset -o "$app/Contents/Resources/AppIcon.icns"
rm -rf dist/AppIcon.iconset

# Nothing inside may still point at Homebrew.
for f in "$app"/Contents/Resources/bin/* "$app"/Contents/Resources/lib/*; do
  if otool -L "$f" | tail -n +2 | grep -q -e /opt/homebrew -e /usr/local; then
    print -u2 "still tied to Homebrew: $f"; exit 1
  fi
done

for f in "$app"/Contents/Resources/lib/* "$app"/Contents/Resources/bin/*; do codesign --force -s - "$f" 2>/dev/null; done
codesign --force --deep -s - "$app"
codesign --verify --deep --strict "$app"
print "built $app ($(du -sh "$app" | cut -f1))"

[[ "${1:-}" == "--no-install" ]] && exit 0
if [[ -e "$target" ]]; then
  # Only ever replace an older Slim, never some other app of the same name.
  found="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$target/Contents/Info.plist" 2>/dev/null || true)"
  [[ "$found" == "$id" ]] || { print -u2 "$target is a different app ($found). Not replacing it."; exit 1; }
  rm -rf "$target"
fi
ditto "$app" "$target"
print "installed $target"
