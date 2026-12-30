#!/bin/sh
# Test that systemd accepts the units of vps/self-update.sh without a warning. A machine with a
# broken unit starts no update, so it cannot repair itself. It needs systemd-analyze, so
# test/run.sh skips this folder and CI runs "make verify-units".
set -eu
# shellcheck source=../harness.sh
. "$(dirname "$0")/../harness.sh"
# The harness takes its folder for test/.
repo=$(dirname "$repo")
PATH=$repo/test/fakes:$PATH

HOME=$tmp/home
export HOME
sh "$repo/vps/self-update.sh" --install >"$tmp/out" 2>&1 || fail "--install failed: $(cat "$tmp/out")"

cd "$HOME/.config/systemd/user"
# systemd-analyze exits 0 after some warnings, so any output fails.
out=$(systemd-analyze verify ./lagom-update.service ./lagom-update-now.service ./lagom-update.timer 2>&1) ||
	fail "systemd-analyze failed: $out"
[ -z "$out" ] || fail "systemd-analyze warns: $out"
printf 'units: ok\n'
