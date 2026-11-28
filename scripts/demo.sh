#!/usr/bin/env bash
# Records docs/images/demo.gif: boots the quick-start app (test/quickstart,
# built by `mix test --only quickstart`) in dev and records it with
# test/browser/demo.mjs. Needs the test/browser packages (npm ci).
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
app="$root/test/tmp/quickstart_dev"

if [ ! -d "$app/_build/dev" ]; then
  echo "build the quick-start app first: mix test --only quickstart" >&2
  exit 1
fi

log="$(mktemp)"
(cd "$app" && MIX_ENV=dev QUICKSTART_DEPS="$root/deps" QUICKSTART_LOCK="$root/mix.lock" \
  QUICKSTART_DB="$app/quickstart_demo.db" mix run --no-halt >"$log" 2>&1) &
server=$!
trap 'kill $server 2>/dev/null || true; pkill -f "quickstart_demo.db" 2>/dev/null || true' EXIT

for _ in $(seq 1 120); do
  port="$(grep -o 'QUICKSTART_PORT=[0-9]*' "$log" | cut -d= -f2 || true)"
  [ -n "$port" ] && break
  sleep 1
done
[ -n "${port:-}" ] || { cat "$log"; exit 1; }

node "$root/test/browser/demo.mjs" "http://127.0.0.1:$port/" "$root/docs/images/demo.gif"
