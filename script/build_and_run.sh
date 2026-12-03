#!/usr/bin/env bash
set -euo pipefail

mode="${1:-run}"
case "$mode" in
    run|--debug|--logs|--telemetry|--verify) ;;
    *) printf 'Usage: %s [--debug|--logs|--telemetry|--verify]\n' "$0" >&2; exit 2 ;;
esac

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
app="$root/dist/KeyCorrect.app"
pkill -f "^$app/Contents/MacOS/KeyCorrect$" 2>/dev/null || true
"$root/scripts/bundle.sh" --app-only

if [[ "$mode" == "--debug" ]]; then
    exec lldb -- "$app/Contents/MacOS/KeyCorrect"
fi

/usr/bin/open -n "$app"
case "$mode" in
    --logs) exec /usr/bin/log stream --info --style compact --predicate 'process == "KeyCorrect"' ;;
    --telemetry) exec /usr/bin/log stream --info --style compact --predicate 'subsystem == "dev.keycorrect.KeyCorrect"' ;;
    --verify)
        sleep 1
        pgrep -f "^$app/Contents/MacOS/KeyCorrect$" >/dev/null
        ;;
esac
