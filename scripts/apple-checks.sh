#!/usr/bin/env bash
# Says which jobs on GitHub's Mac machines the changes since commit $1 need, as lines for $GITHUB_OUTPUT.
# If it can't tell what changed, it asks for all of them.
set -uo pipefail
export LC_ALL=C # so grep reads any file name
all='^"?(\.github/|scripts/apple-checks\.sh)'
if ! changed=$(git -c core.quotepath=false diff --name-only --no-renames "${1:-unknown}" HEAD --); then changed=.github/; fi
needs() { if grep -qE "$all|$2" <<<"$changed"; then echo "$1=true"; else echo "$1=false"; fi; }
needs ios '^"?(ios|watch)/'                                  # the iPhone app contains the Watch app
needs watch '^"?(watch|ios/(Navi|Navi\.xcodeproj|Config))/' # built from the iPhone app's code and Xcode project too
needs mac '^"?(mac|ios/Navi)/'                               # built from the iPhone app's code too
