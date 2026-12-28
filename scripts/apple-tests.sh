#!/usr/bin/env bash
# Runs the app tests on this Mac, in place of GitHub's Mac jobs (see .github/workflows/ci.yml).
#   scripts/apple-tests.sh [--post] [ios] [duo] [watch] [mac] [mac-ui]
# Without names it runs what the changes since origin/main need, except mac-ui: that one takes over the mouse and keyboard.
# --post writes each result on the commit in GitHub. It needs a clean checkout, so the result belongs to that commit.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
post=; jobs=()
for arg in "$@"; do
  case $arg in
    --post) post=1 ;;
    ios | duo | watch | mac | mac-ui) jobs+=("$arg") ;;
    *) sed -n '2,5p' "$0"; exit 2 ;;
  esac
done
if [ ${#jobs[@]} -eq 0 ]; then
  needs=$(bash scripts/apple-checks.sh "$(git merge-base origin/main HEAD)")
  for job in ios watch mac; do
    if grep -q "^$job=true" <<<"$needs"; then jobs+=("$job"); [ $job != ios ] || jobs+=(duo); fi
  done
  [ ${#jobs[@]} -gt 0 ] || { echo "Nothing here changes an app."; exit 0; }
  if grep -q "^mac=true" <<<"$needs"; then echo "Not run: mac-ui. Ask for it by name when nobody is using this Mac."; fi
fi
clean() { [ -z "$(git status --porcelain)" ]; }
if [ -n "$post" ] && ! clean; then echo "Commit your changes first: a result is posted for a commit."; exit 1; fi
sha=$(git rev-parse HEAD); xcode=$(xcodebuild -version | head -1); out=build/apple-tests; device=
mkdir -p $out
remove() { if [ -n "$device" ]; then xcrun simctl shutdown "$device"; xcrun simctl delete "$device"; device=; fi 2>/dev/null; }
trap remove EXIT
trap 'exit 130' INT TERM # or the next test starts, and the one stopped is posted as failed
# A new simulator is busy for minutes, and drops taps and launches meanwhile. Waits up to 8 minutes, as on GitHub.
calm() {
  local try
  for try in $(seq 48); do
    awk -v load="$(sysctl -n vm.loadavg | awk '{ print $2 }')" -v cores="$(sysctl -n hw.ncpu)" 'BEGIN { exit !(load < cores) }' && return
    sleep 10
  done
}
release() { # <job> <project> <platform> [more]
  local name=$1 project=$2 platform=$3; shift 3
  xcodebuild build -quiet -project "$project" -scheme Navi -configuration Release -destination "generic/platform=$platform" -derivedDataPath "$out/Navi-${project%%/*}" "$@" >"$out/$name-release.log" 2>&1
}
# A new simulator each time, so nothing left over from another run matters.
simulator() { # <system> <start of the device's name>
  local type runtime
  read -r type runtime < <(xcrun simctl list -j | jq -r --arg os "$1" --arg name "$2" '
    [.runtimes[] | select(.isAvailable and .platform == $os)] | sort_by(.version | split(".") | map(tonumber)) | last as $r
    | [$r.supportedDeviceTypes[] | select(.name | startswith($name))] | first | "\(.identifier) \($r.identifier)"')
  device=$(xcrun simctl create "Navi tests" "$type" "$runtime") && xcrun simctl bootstatus "$device" -b >/dev/null
}
check() { # <job> <project> <scheme> <destination> [more]
  local name=$1 project=$2 scheme=$3 destination=$4; shift 4
  xcodebuild test -project "$project" -scheme "$scheme" -destination "$destination" -derivedDataPath "$out/$scheme-${project%%/*}" -resultBundlePath "$out/$name.xcresult" "$@" >"$out/$name.log" 2>&1
}
run() {
  case $1 in
    ios) simulator iOS "iPhone 18 Pro" && check ios ios/Navi.xcodeproj Navi "id=$device" \
      && release ios ios/Navi.xcodeproj iOS CODE_SIGNING_ALLOWED=NO ;;
    duo) simulator iOS "iPhone Duo" && check duo ios/Navi.xcodeproj Navi "id=$device" ;;
    watch) simulator watchOS "Apple Watch" && calm && check watch ios/Navi.xcodeproj NaviWatch "id=$device" ;;
    mac) check mac mac/Navi.xcodeproj Navi platform=macOS -only-testing:NaviTests \
      && release mac mac/Navi.xcodeproj macOS ;;
    mac-ui) check mac-ui mac/Navi.xcodeproj Navi platform=macOS -only-testing:NaviUITests ;;
  esac
}
failed=0
for job in "${jobs[@]}"; do
  rm -rf "$out/$job.log" "$out/$job-release.log" "$out/$job.xcresult"
  if run "$job"; then state=success; else state=failure; failed=1; fi
  remove
  echo "$job: $state ($out/$job.log, or $out/$job-release.log for the version people run)"
  grep -hE "\.swift:[0-9]+:.* error: |Executed [0-9]+ tests" "$out/$job.log" "$out/$job-release.log" 2>/dev/null | sort -u | cut -c1-240
  if [ -n "$post" ]; then
    if ! clean || [ "$(git rev-parse HEAD)" != "$sha" ]; then echo "The checkout changed while this ran, so nothing was posted."; exit 1; fi
    gh api "repos/{owner}/{repo}/statuses/$sha" -f state=$state -f context="$job (Emma's Mac)" -f description="$xcode, scripts/apple-tests.sh" --silent || failed=1
  fi
done
exit $failed
