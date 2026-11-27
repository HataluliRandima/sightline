#!/usr/bin/env bash
# Runs the test suite on every locally installed Elixir/OTP pairing (asdf),
# each with its own build root and lock file. Results land in
# test/tmp/matrix/. Usage: scripts/matrix.sh [extra mix test args]
set -u
cd "$(dirname "$0")/.."
mkdir -p test/tmp/matrix
EXTRA=("$@")
# elixir otp live_view
COMBOS=("1.15.8-otp-26 26.1.2 0.20" "1.17.0 27.0 1.0" "1.17.1 27.0 1.1" "1.20.1-otp-29 29.0 1.2")
status=0
for combo in "${COMBOS[@]}"; do
  read -r ex otp lv <<< "$combo"
  root="_build_matrix/${ex}_${otp}_lv${lv}"
  out="test/tmp/matrix/elixir${ex}_otp${otp}_lv${lv}.txt"
  mkdir -p "$root"
  echo "== Elixir $ex / OTP $otp / LiveView $lv"
  MIX_ENV=test SIGHTLINE_LV=$lv ASDF_ELIXIR_VERSION=$ex ASDF_ERLANG_VERSION=$otp \
    MIX_BUILD_ROOT="$root/_build" MIX_DEPS_PATH="$root/deps" SIGHTLINE_LOCKFILE="$root/mix.lock" \
    mix do deps.get + test --warnings-as-errors "${EXTRA[@]}" > "$out" 2>&1
  rc=$?
  [ $rc -ne 0 ] && status=1
  echo "   exit=$rc $(grep -E '[0-9]+ tests?, [0-9]+ failures?' "$out" | tail -1)"
done
exit $status
