#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

build_dir="$PWD/build/ios16-diagnostics"
bundle_id="local.tds.carkit.ios16diagnostics"
ipa_name="CarWithin-1.0.5-ios16-diagnostics-TrollStore.ipa"
mkdir -p "$build_dir"
staging="$(mktemp -d "$build_dir/staging.XXXXXX")"
trap 'rm -rf "$staging"' EXIT

if [[ -d App/BundledIdentity ]]; then
  echo "Build from a checkout without staged accessory credentials." >&2
  exit 1
fi
command -v ldid >/dev/null

xcodebuild -project TDSCarKit.xcodeproj -scheme TDSCarKit \
  -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' \
  -derivedDataPath "$build_dir/DerivedData" \
  ARCHS=arm64 PRODUCT_BUNDLE_IDENTIFIER="$bundle_id" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build

mkdir "$staging/Payload"
app="$staging/Payload/TDSCarKit.app"
ditto "$build_dir/DerivedData/Build/Products/Release-iphoneos/TDSCarKit.app" "$app"
plist="$app/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :CFBundleDisplayName CarWithin Diag' "$plist"
/usr/libexec/PlistBuddy -c 'Set :CFBundleVersion 18' "$plist"
binary="$app/$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$plist")"
[[ "$(xcrun lipo -archs "$binary")" == "arm64" ]]

# Preserve the project's Wi-Fi info entitlement for TrollStore's installer.
if [[ -d "$app/Frameworks" ]]; then
  while IFS= read -r -d '' dylib; do
    ldid -S "$dylib"
  done < <(find "$app/Frameworks" -type f -name '*.dylib' -print0)
fi
ldid -SApp/TDSCarKit.entitlements "$binary"
ldid -e "$binary" > "$staging/entitlements.plist"

python3 - "$plist" "$staging/entitlements.plist" "$bundle_id" <<'PY'
import pathlib, plistlib, sys

info = plistlib.loads(pathlib.Path(sys.argv[1]).read_bytes())
entitlements = plistlib.loads(pathlib.Path(sys.argv[2]).read_bytes())
expected = plistlib.loads(pathlib.Path("App/TDSCarKit.entitlements").read_bytes())
assert info["CFBundleIdentifier"] == sys.argv[3]
assert info["MinimumOSVersion"] == "16.0"
assert info["CFBundleShortVersionString"] == "1.0.5"
assert info["CFBundleVersion"] == "18"
assert info["NSLocalNetworkUsageDescription"]
assert {"_airplay._tcp", "_carplay-ctrl._tcp", "_tds-carkit._tcp"} <= set(info["NSBonjourServices"])
assert entitlements == expected
app = pathlib.Path(sys.argv[1]).parent
for filename in ("certificate.p7b", "leaf.cer", "private.x963", "embedded.mobileprovision"):
    assert not any(app.rglob(filename)), filename
PY

ditto -c -k --norsrc --keepParent "$staging/Payload" "$staging/$ipa_name"
unzip -tq "$staging/$ipa_name"
mv -f "$staging/$ipa_name" "$build_dir/$ipa_name"
(cd "$build_dir" && shasum -a 256 "$ipa_name" > SHA256SUMS)
echo "$build_dir/$ipa_name"
