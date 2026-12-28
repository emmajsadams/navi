#!/bin/sh
# Builds the Mac app, signs it for TestFlight, checks it and uploads it.
# With --check it does everything except the upload. See "TestFlight" in docs/mac.md. The iPhone app has its own, ios/testflight.sh.
set -eu
fail() { echo "$1" >&2; exit 1; }
upload=yes
case "$#:${1:-}" in
  0:) ;;
  1:--check) upload=no ;;
  *) fail "Usage: mac/testflight.sh [--check]" ;;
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
build=$(git rev-list --count "$commit") # goes up with every merge. Apple counts Mac builds apart from iPhone ones
out=$(mktemp -d)
trap 'git worktree remove --force "$out/src" 2>/dev/null || true; rm -rf "$out"' EXIT
trap 'exit 1' HUP INT TERM
# From the commit, not this folder: Xcode would pack any stray file in mac/Navi into the app, even one git ignores.
git worktree add -q --detach "$out/src" "$commit"
echo "Build $build from $commit"

xcodebuild archive -quiet -project "$out/src/mac/Navi.xcodeproj" -scheme Navi -destination 'generic/platform=macOS' \
  -archivePath "$out/Navi.xcarchive" -derivedDataPath "$out/derived" CURRENT_PROJECT_VERSION="$build" CODE_SIGNING_ALLOWED=NO
# The export reads what the app may do from a signature, so give it a temporary one.
codesign -f -s - --entitlements "$out/src/mac/Config/Navi.entitlements" "$out/Navi.xcarchive/Products/Applications/Navi.app"

export_app() { # destination, folder
  cat > "$out/options.plist" <<PLIST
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
PLIST
  xcodebuild -exportArchive -archivePath "$out/Navi.xcarchive" -exportOptionsPlist "$out/options.plist" -exportPath "$out/$2" \
    -allowProvisioningUpdates -authenticationKeyPath "$key" -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID"
}

# Sign a copy and look at it before anything is sent.
export_app export signed
pkgutil --check-signature "$out/signed/Navi.pkg" >/dev/null || fail "The installer's signature is not valid"
pkgutil --expand-full "$out/signed/Navi.pkg" "$out/pkg"
app=$(find "$out/pkg" -type d -name Navi.app -prune)
[ -d "$app" ] || fail "The installer doesn't hold exactly one Navi.app"
codesign --verify --strict "$app" || fail "The app's signature is not valid"
codesign -dvv "$app" 2>&1 | grep -q '^Authority=Apple Distribution' || fail "The app is not signed for distribution"
[ "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" = com.emmajsadams.navi ] || fail "Wrong bundle ID"
[ "$(plutil -extract CFBundleVersion raw "$app/Contents/Info.plist")" = "$build" ] || fail "The build number is not $build"
codesign -d --entitlements - --xml "$app" 2>/dev/null > "$out/entitlements.plist"
# TestFlight can't use a Mac build without these, though other Mac apps can go without.
[ -f "$app/Contents/embedded.provisionprofile" ] || fail "The app has no provisioning profile"
[ "$(plutil -extract 'com\.apple\.application-identifier' raw "$out/entitlements.plist" 2>/dev/null)" = "$team.com.emmajsadams.navi" ] || fail "The signature has the wrong application identifier, or none"
for right in app-sandbox network.client; do
  [ "$(plutil -extract "$(printf 'com.apple.security.%s' "$right" | sed 's/\./\\./g')" raw "$out/entitlements.plist")" = true ] || fail "The app is missing $right"
done
if [ "$(plutil -extract 'com\.apple\.security\.get-task-allow' raw "$out/entitlements.plist" 2>/dev/null)" = true ]; then fail "This is a development build"; fi
echo "Navi.app: OK"

if [ "$upload" = no ]; then echo "Checked, not uploaded."; exit; fi
export_app upload uploaded
echo "Uploaded build $build. Apple takes a while to process it."
