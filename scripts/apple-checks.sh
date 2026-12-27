#!/usr/bin/env bash
# Says which jobs on GitHub's Mac machines the changes since commit $1 need, as lines for $GITHUB_OUTPUT.
# If it can't tell what changed, it asks for all of them.
set -uo pipefail
all='^"?(\.github/|scripts/apple-checks\.sh)'
if ! changed=$(git -c core.quotepath=false diff --name-only --no-renames "${1:-unknown}" HEAD --); then changed=.github/; fi
needs() { if grep -qE "$all|$2" <<<"$changed"; then echo "$1=true"; else echo "$1=false"; fi; }
needs ios '^"?(ios|watch)/'                            # the iPhone app contains the Watch app
needs watch '^"?(watch|ios/Navi\.xcodeproj|ios/Config)/' # one Xcode project builds both
needs mac '^"?(mac|ios/Navi)/'                         # the Mac app is built from the iPhone app's code too
