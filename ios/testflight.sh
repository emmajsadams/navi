#!/bin/sh
# Builds the iPhone and Apple Watch apps, signs them for TestFlight, checks them and uploads them.
# With --check it does everything except the upload. See "TestFlight" in docs/ios.md.
set -eu
fail() { echo "$1" >&2; exit 1; }
upload=yes
case "$#:${1:-}" in
  0:) ;;
  1:--check) upload=no ;;
  *) fail "Usage: ios/testflight.sh [--check]" ;;
esac
cd "$(dirname "$0")/.."
: "${ASC_KEY_ID:?Set ASC_KEY_ID to the App Store Connect key ID}" "${ASC_ISSUER_ID:?Set ASC_ISSUER_ID to the issuer ID}"
key="${ASC_KEY_PATH:-$HOME/.appstoreconnect/private_keys/AuthKey_$ASC_KEY_ID.p8}"
[ -f "$key" ] || fail "No key at $key"
team=$(sed -nE 's/^DEVELOPMENT_TEAM *= *([A-Z0-9]{10}) *(\/\/.*)?$/\1/p' ios/Config/Local.xcconfig 2>/dev/null || true)
[ "$(printf '%s\n' "$team" | wc -l)" -eq 1 ] || fail "ios/Config/Local.xcconfig sets DEVELOPMENT_TEAM more than once"
[ -n "$team" ] || fail "Put DEVELOPMENT_TEAM = <team ID> in ios/Config/Local.xcconfig"
[ "$(git rev-parse --is-shallow-repository)" = false ] || fail "This clone has no history, so the build number would be wrong. Run git fetch --unshallow."
if [ "$upload" = yes ]; then
  git fetch -q origin main
  [ "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" ] || fail "Upload only what is merged: check out origin/main first."
fi

commit=$(git rev-parse HEAD)
build=$(git rev-list --count "$commit") # goes up with every merge, and is the same for the phone, the watch and the complication
out=$(mktemp -d)
trap 'git worktree remove --force "$out/src" 2>/dev/null || true; rm -rf "$out"' EXIT
trap 'exit 1' HUP INT TERM
# From the commit, not this folder: Xcode would pack any stray file in ios/Navi into the app, even one git ignores.
git worktree add -q --detach "$out/src" "$commit"
echo "Build $build from $commit"

# The phone app has no entitlements. If it gets some, they must be added to its temporary signature below.
xcodebuild -showBuildSettings -project "$out/src/ios/Navi.xcodeproj" -target Navi -configuration Release > "$out/settings" 2>/dev/null || fail "Can't read the iPhone app's build settings"
if grep -qE ' CODE_SIGN_ENTITLEMENTS = .' "$out/settings"; then
  fail "The iPhone app has entitlements now. Update this script to sign with them."
fi
# Not signed while building: that needs a registered watch. The export below signs with Apple's own distribution certificate.
xcodebuild archive -quiet -project "$out/src/ios/Navi.xcodeproj" -scheme Navi -destination 'generic/platform=iOS' \
  -archivePath "$out/Navi.xcarchive" -derivedDataPath "$out/derived" CURRENT_PROJECT_VERSION="$build" CODE_SIGNING_ALLOWED=NO
app="$out/Navi.xcarchive/Products/Applications/Navi.app"
# The export reads what each part may do from a signature, so give them a temporary one. Inner parts first.
codesign -f -s - --entitlements "$out/src/watch/Config/NaviWatch.entitlements" "$app"/Watch/*.app/PlugIns/*.appex
codesign -f -s - --entitlements "$out/src/watch/Config/NaviWatch.entitlements" "$app"/Watch/*.app
codesign -f -s - "$app"

export_app() { # destination, folder
  cat > "$out/options.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
	<key>method</key><string>app-store-connect</string>
	<key>destination</key><string>$1</string>
	<key>signingStyle</key><string>automatic</string>
	<key>teamID</key><string>$team</string>
	<key>manageAppVersionAndBuildNumber</key><false/>
	<key>testFlightInternalTestingOnly</key><true/>
</dict></plist>
EOF
  xcodebuild -exportArchive -archivePath "$out/Navi.xcarchive" -exportOptionsPlist "$out/options.plist" -exportPath "$out/$2" \
    -allowProvisioningUpdates -authenticationKeyPath "$key" -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID"
}

# Sign a copy and look at it before anything is sent.
export_app export signed
mkdir "$out/ipa"
ditto -xk "$out/signed/Navi.ipa" "$out/ipa"
group=group.com.emmajsadams.navi
check() { # app, "group" if it shares data
  name=$(basename "$1")
  codesign --verify --strict "$1" || fail "$name: the signature is not valid"
  codesign -dvv "$1" 2>&1 | grep -q '^Authority=Apple Distribution' || fail "$name: not signed for distribution"
  [ "$(plutil -extract CFBundleVersion raw "$1/Info.plist")" = "$build" ] || fail "$name: the build number is not $build"
  codesign -d --entitlements - --xml "$1" 2>/dev/null > "$out/entitlements.plist"
  [ "$(plutil -extract get-task-allow raw "$out/entitlements.plist")" = false ] || fail "$name: this is a development build"
  groups=$(plutil -extract 'com\.apple\.security\.application-groups' json -o - "$out/entitlements.plist" 2>/dev/null) || groups=
  if [ "${2:-}" = group ]; then want="[\"$group\"]"; else want=; fi
  [ "$groups" = "$want" ] || fail "$name: wrong App Group"
  echo "$name: OK"
}
signed="$out/ipa/Payload/Navi.app"
check "$signed"
check "$signed"/Watch/NaviWatch.app group
check "$signed"/Watch/NaviWatch.app/PlugIns/NaviWatchWidget.appex group

if [ "$upload" = no ]; then echo "Checked, not uploaded."; exit; fi
export_app upload uploaded
echo "Uploaded build $build. Apple takes a while to process it."
