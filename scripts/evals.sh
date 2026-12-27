#!/bin/sh
# Keeps promptfoo local: no telemetry, update checks or sharing, and its database inside the ignored .navi folder.
set -e
cd "$(dirname "$0")/.."
export PROMPTFOO_DISABLE_TELEMETRY=1 PROMPTFOO_DISABLE_UPDATE=1 PROMPTFOO_DISABLE_SHARING=1 PROMPTFOO_CONFIG_DIR="$PWD/.navi/promptfoo"
command="$1"; shift
case "$command" in
  run) pnpm -s navi:up && exec node_modules/.bin/promptfoo eval -c evals/promptfoo/promptfooconfig.yaml --no-cache -j 8 "$@" ;;
  view) exec node_modules/.bin/promptfoo view "$@" ;;
esac
