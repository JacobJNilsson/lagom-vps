#!/bin/sh
# Test vps/first-factory.sh and vps/start-factories.sh: start the first factory, and at boot.
set -eu
# shellcheck source=harness.sh
. "$(dirname "$0")/harness.sh"

script=$repo/vps/first-factory.sh
start=$repo/vps/start-factories.sh
HOME=$tmp/home
export HOME
# Only the fake home holds lfy and lagom-trust, whatever the PATH of this machine holds.
PATH=$repo/test/fakes:/usr/bin:/bin
unset XDG_RUNTIME_DIR

list=$HOME/.config/lagom-vps/autostart
unit_file=$HOME/.config/systemd/user/lagom-factories.service
bus="XDG_RUNTIME_DIR=/run/user/$(id -u)"

fresh_vps() {
	reset_state
	rm -rf "$HOME"
	mkdir -p "$HOME/.local/bin"
	cp "$repo/test/fixtures/home-bin/lfy" "$repo/test/fixtures/home-bin/lagom-trust" "$HOME/.local/bin/"
}

# apply ARG...: run the script for the folder ~/work.
apply() {
	rc=0
	out=$(sh "$script" --factory work "$@" 2>&1) || rc=$?
}

# --check and --dry-run change nothing on a fresh VPS.
fresh_vps
apply --check
[ "$rc" = 1 ] || fail "fresh --check exited $rc, want 1: $out"
[ "$(printf '%s\n' "$out" | grep -c '^MISSING: ')" = 5 ] || fail "want five MISSING lines: $out"
apply --dry-run
[ "$rc" = 0 ] || fail "--dry-run exited $rc: $out"
assert_has "$out" "would write: $unit_file"
log_lacks "^lfy up|^lagom-trust |^systemd-run |daemon-reload|enable lagom"
[ "$(ls -A "$HOME")" = .local ] || fail "--check or --dry-run wrote a file"

# A fresh VPS gets a trusted folder, the list, the enabled unit and a started lead.
fresh_vps
apply
[ "$rc" = 0 ] || fail "fresh run exited $rc: $out"
log_has "^lagom-trust add $HOME/work$"
[ "$(cat "$list")" = "$HOME/work" ] || fail "wrong list: $(cat "$list")"
[ "$(stat -c %a "$list")" = 600 ] || fail "wrong mode of the list"
grep -qxF 'ExecStart=%h/.local/share/lagom-vps/vps/start-factories.sh' "$unit_file" || fail "wrong unit"
[ -x "$start" ] || fail "the unit cannot run start-factories.sh"
log_has "^systemctl --user daemon-reload \($bus\)$"
log_has "^systemctl --user enable lagom-factories.service \($bus\)$"
log_has "^systemd-run --user --scope --collect --quiet --unit=lagom-up-work-[0-9]+ lfy up \($bus\)$"
log_has "^lfy up \(in $HOME/work\)$"
assert_has "$out" "^ok: the lead of lfy-work started$"
apply --check
[ "$rc" = 0 ] || fail "--check after a run exited $rc: $out"

# A second run adds no list line and starts nothing.
reset_log
apply
[ "$rc" = 0 ] || fail "second run exited $rc: $out"
assert_lacks "$out" "^changed:"
[ "$(cat "$list")" = "$HOME/work" ] || fail "wrong list: $(cat "$list")"
log_lacks "^lfy up|^systemd-run "

# A failed "lfy up", and a lead that is not ready after it, need a person.
for state in lead-fails lead-waits; do
	fresh_vps
	: >"$FAKE_STATE/$state"
	apply
	[ "$rc" = 3 ] || fail "$state exited $rc, want 3: $out"
	assert_has "$out" "^PERSON: The lead of lfy-work needs an answer in its terminal.$"
	assert_has "$out" "press Ctrl-b d"
	log_has "^lfy up "
	case $state in
	lead-fails) assert_has "$out" "the lead did not start: its SessionStart hook" ;;
	lead-waits) assert_has "$out" "The lead already runs and was shown." ;;
	esac
done

# A missing lagom-trust is reported once, and --check then runs no lead check.
rm "$HOME/.local/bin/lagom-trust"
reset_log
apply --check
[ "$rc" = 1 ] || fail "--check without lagom-trust exited $rc, want 1: $out"
[ "$(printf '%s\n' "$out" | grep -c '^MISSING: ')" = 1 ] || fail "want one MISSING line: $out"
assert_has "$out" "^MISSING: lfy and lagom-trust are on the PATH$"
assert_has "$out" "fix: run laptop/new-machine.sh"
log_lacks "^lfy "

# A home without lfy starts its factory with sfy, under the folder's name.
fresh_vps
rm "$HOME/.local/bin/lfy"
apply
[ "$rc" = 0 ] || fail "a run without lfy exited $rc: $out"
log_has "^systemd-run --user --scope --collect --quiet --unit=lagom-up-work-[0-9]+ sfy up \($bus\)$"
log_has "^sfy up \(in $HOME/work\)$"
log_lacks "^lfy "
assert_has "$out" "^ok: the lead of work started$"
apply --check
[ "$rc" = 0 ] || fail "--check without lfy exited $rc: $out"
assert_has "$out" "^ok: the lead of work is ready$"

# The list keeps a line without a newline at its end.
fresh_vps
mkdir -p "$(dirname "$list")"
printf '%s' "$HOME/other" >"$list"
apply
[ "$(cat "$list")" = "$HOME/other
$HOME/work" ] || fail "wrong list: $(cat "$list")"

# At boot, a missing folder is skipped and a failed folder does not stop the next one.
fresh_vps
mkdir -p "$(dirname "$list")" "$HOME/failing" "$HOME/third"
: >"$HOME/failing/.lead-fails"
printf '%s\n' "$HOME/gone" "$HOME/failing" "$HOME/third" >"$list"
rc=0
out=$("$start" 2>&1) || rc=$?
[ "$rc" = 1 ] || fail "a failed folder exited $rc, want 1: $out"
assert_has "$out" "^note: $HOME/gone is missing"
assert_has "$out" "^failed: $HOME/failing$"
log_has "^lfy up \(in $HOME/third\)$"
assert_has "$out" "^ok: the lead of lfy-third started$"

# Without a list there is nothing to start.
fresh_vps
sh "$start" || fail "no list exited $?"
log_lacks "^lfy "

printf 'first-factory: ok\n'
