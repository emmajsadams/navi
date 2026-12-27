#!/bin/sh
# Builds the iPhone and Apple Watch apps, signs them for TestFlight and uploads them. See "TestFlight" in docs/ios.md.
# With --check it does everything except the upload.
set -eu
cd "$(dirname "$0")/.."
: "${ASC_KEY_ID:?Set ASC_KEY_ID to the App Store Connect key ID}" "${ASC_ISSUER_ID:?Set ASC_ISSUER_ID to the issuer ID}"
key="${ASC_KEY_PATH:-$HOME/.appstoreconnect/private_keys/AuthKey_$ASC_KEY_ID.p8}"
team=$(sed -n 's/^DEVELOPMENT_TEAM *= *//p' ios/Config/Local.xcconfig)
[ -f "$key" ] || { echo "No key at $key" >&2; exit 1; }
[ -n "$team" ] || { echo "Put DEVELOPMENT_TEAM in ios/Config/Local.xcconfig" >&2; exit 1; }
destination=upload
[ "${1:-}" = --check ] && destination=export
if [ "$destination" = upload ]; then
  git fetch -q origin main
  [ -z "$(git status --porcelain)" ] && [ "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" ] || { echo "Upload only what is merged: check out an unchanged origin/main first." >&2; exit 1; }
fi

build=$(git rev-list --count HEAD) # goes up with every merge, and is the same for the phone, the watch and the complication
out=$(mktemp -d)
echo "Build $build, in $out"
# Not signed while building: that needs a registered watch. The export below signs with Apple's own distribution certificate.
xcodebuild archive -quiet -project ios/Navi.xcodeproj -scheme Navi -destination 'generic/platform=iOS' \
  -archivePath "$out/Navi.xcarchive" -derivedDataPath "$out/derived" CURRENT_PROJECT_VERSION="$build" CODE_SIGNING_ALLOWED=NO
app="$out/Navi.xcarchive/Products/Applications/Navi.app"
# The export reads what each part may do from a signature, so give them a temporary one. Inner parts first.
codesign -f -s - --entitlements watch/Config/NaviWatch.entitlements "$app"/Watch/*.app/PlugIns/*.appex
codesign -f -s - --entitlements watch/Config/NaviWatch.entitlements "$app"/Watch/*.app
codesign -f -s - "$app"

cat > "$out/options.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
	<key>method</key><string>app-store-connect</string>
	<key>destination</key><string>$destination</string>
	<key>signingStyle</key><string>automatic</string>
	<key>teamID</key><string>$team</string>
	<key>manageAppVersionAndBuildNumber</key><false/>
	<key>testFlightInternalTestingOnly</key><true/>
</dict></plist>
EOF
xcodebuild -exportArchive -archivePath "$out/Navi.xcarchive" -exportOptionsPlist "$out/options.plist" -exportPath "$out/export" \
  -allowProvisioningUpdates -authenticationKeyPath "$key" -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID"
