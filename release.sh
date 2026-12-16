#!/bin/sh
set -eu
set -o pipefail

source_dir=$(cd "$(dirname "$0")" && pwd -P)
output_dir=${1:-"$source_dir/dist"}
mkdir -p "$output_dir"
output_dir=$(cd "$output_dir" && pwd -P)
stage=$(mktemp -d "$output_dir/.launcher-release.XXXXXX")
trap 'rm -rf "$stage"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

if [ -n "${NOTARY_PROFILE:-}" ] && [ -z "${SIGN_IDENTITY:-}" ]; then
  printf '%s\n' 'Set SIGN_IDENTITY to a Developer ID Application identity before notarizing.' >&2
  exit 1
fi

app=$("$source_dir/build.sh" "$stage" | tail -n 1)
# The app path exists only after a successful build and signature verification.
test -d "$app"
version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$app/Contents/Info.plist")
if [ -n "${NOTARY_PROFILE:-}" ]; then
  /usr/bin/ditto -c -k --keepParent "$app" "$stage/submission.zip"
  /usr/bin/xcrun notarytool submit "$stage/submission.zip" --keychain-profile "$NOTARY_PROFILE" --wait
  /usr/bin/xcrun stapler staple "$app"
  /usr/bin/xcrun stapler validate "$app"
  /usr/sbin/spctl --assess --type execute --verbose=2 "$app"
  flavor=arm64
  signing='Developer ID signed and notarized. The ticket is stapled to the app.'
else
  flavor=arm64-local
  signing='Local test build. Developer ID notarization has not been performed.'
fi

bundle_name=${app##*/}
release_name=$(printf '%s' "${bundle_name%.app}" | tr ' ' '-')
zip="$release_name-$version-$flavor.zip"
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$app" "$stage/$zip"
mkdir "$stage/verify"
/usr/bin/ditto -x -k "$stage/$zip" "$stage/verify"
/usr/bin/codesign --verify --strict --deep "$stage/verify/$bundle_name"
if [ -n "${NOTARY_PROFILE:-}" ]; then
  /usr/bin/xcrun stapler validate "$stage/verify/$bundle_name"
fi
(cd "$stage" && /usr/bin/shasum -a 256 "$zip" > "$zip.sha256")
mv -f "$stage/$zip" "$stage/$zip.sha256" "$output_dir/"
printf '%s\n%s\n' "$signing" "$output_dir/$zip"
