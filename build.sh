#!/bin/sh
set -eu

source_dir=$(cd "$(dirname "$0")" && pwd -P)
output_dir=${1:-"$source_dir/dist"}
mkdir -p "$output_dir"
output_dir=$(cd "$output_dir" && pwd -P)
stage=$(mktemp -d "$output_dir/.launcher-build.XXXXXX")
trap 'rm -rf "$stage"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
plist="$source_dir/Resources/Info.plist"
app_name=$(/usr/libexec/PlistBuddy -c 'Print CFBundleName' "$plist")
executable=$(/usr/libexec/PlistBuddy -c 'Print CFBundleExecutable' "$plist")
app="$app_name.app"
bundle="$stage/$app"
contents="$bundle/Contents"
helper="$contents/Helpers/Rosetta Setup.app"

cd "$source_dir"
mkdir -p "$contents/MacOS" "$contents/Resources" "$helper/Contents/MacOS"
cp Resources/Info.plist "$contents/"
cp Resources/launch-game.sh Resources/game.sb Resources/AppIcon.icns THIRD_PARTY_NOTICES.md "$contents/Resources/"
cp Resources/RosettaInfo.plist "$helper/Contents/Info.plist"

/usr/bin/plutil -lint "$contents/Info.plist" "$helper/Contents/Info.plist"
/usr/bin/xcrun swiftc -parse-as-library -module-cache-path "$stage/module-cache" \
  -target arm64-apple-macosx14.0 -O Launcher.swift Runtime.swift \
  -o "$contents/MacOS/$executable"
/usr/bin/xcrun clang -target x86_64-apple-macosx14.0 -O2 Resources/rosetta-setup.c \
  -o "$helper/Contents/MacOS/RosettaSetup"

/usr/bin/xattr -cr "$bundle"
for component in "$helper" "$bundle"; do
  if [ -n "${SIGN_IDENTITY:-}" ]; then
    /usr/bin/codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$component"
  else
    /usr/bin/codesign --force --sign - "$component"
  fi
done
/usr/bin/codesign --verify --deep --strict "$bundle"

if [ -e "$output_dir/$app" ]; then
  mv "$output_dir/$app" "$stage/previous"
fi
if ! mv "$bundle" "$output_dir/$app"; then
  if [ -e "$stage/previous" ]; then
    mv "$stage/previous" "$output_dir/$app"
  fi
  exit 1
fi
printf '%s\n' "$output_dir/$app"
