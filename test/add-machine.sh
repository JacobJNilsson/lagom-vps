#!/bin/sh
# Test server/add-machine.sh: add a machine, restart only when needed, and keep other edits.
set -eu
# shellcheck source=harness.sh
. "$(dirname "$0")/harness.sh"

script=$repo/server/add-machine.sh
HOME=$tmp/home
export HOME
unset XDG_RUNTIME_DIR

key=AAAAC3NzaC1lZDI1NTE5AAAAIFakeKeyForTestsFakeKeyForTestsFakeKey0001
other_key=AAAAC3NzaC1lZDI1NTE5AAAAIFakeKeyForTestsFakeKeyForTestsFakeKey0002
keys=$HOME/.ssh/authorized_keys
config=$HOME/.config/sfy-web/config.toml
line="restrict,command=\"$HOME/.local/bin/sfy-web node second\" ssh-ed25519 $key sfy-web-agent@second"
block='
[[machine]]
name = "second"
label = "Second user"'

# fresh_server: a running sfy-web, one older key and a factory that has the machine's name.
fresh_server() {
	reset_state
	rm -rf "$HOME"
	mkdir -p "$HOME/.ssh" "${config%/*}"
	# No newline at the end of either file.
	printf 'ssh-ed25519 AAAAolder someone' >"$keys"
	printf '[[factory]]\nname = "second"' >"$config"
	cp "$config" "$tmp/config.old"
	cp "$keys" "$tmp/keys.old"
	touch -d '1 hour ago' "$config"
	: >"$FAKE_STATE/svc-sfy-web.service"
	touch -d '30 minutes ago' "$FAKE_STATE/started-sfy-web.service"
}

run_am() {
	rc=0
	out=$(sh "$script" --name second --label "Second user" --key "$key" "$@" 2>&1) || rc=$?
}

restarts() {
	grep -c '^systemctl --user restart sfy-web.service' "$FAKE_LOG" || true
}

# --check and --dry-run change nothing.
fresh_server
run_am --check
[ "$rc" = 1 ] || fail "fresh --check exited $rc, want 1: $out"
assert_has "$out" "^MISSING: authorized_keys holds the key of second"
assert_has "$out" "^MISSING: config.toml lists the machine second"
run_am --dry-run
[ "$rc" = 0 ] || fail "--dry-run exited $rc: $out"
assert_has "$out" "would write: $config"
assert_has "$out" "would run: systemctl --user restart"
cmp -s "$config" "$tmp/config.old" || fail "config.toml changed"
cmp -s "$keys" "$tmp/keys.old" || fail "authorized_keys changed"
[ "$(ls -A "${config%/*}")" = config.toml ] || fail "--check or --dry-run left a file"
[ "$(restarts)" = 0 ] || fail "--check or --dry-run restarted"

# A fresh server gets the key line and the machine, a copy of each file and one restart.
chmod 640 "$config"
reset_log
run_am
[ "$rc" = 0 ] || fail "fresh run exited $rc: $out"
[ "$(cat "$keys")" = "ssh-ed25519 AAAAolder someone
$line" ] || fail "wrong authorized_keys: $(cat "$keys")"
[ "$(cat "$config")" = "[[factory]]
name = \"second\"
$block" ] || fail "wrong config.toml: $(cat "$config")"
[ "$(stat -c %a "$config")" = 640 ] || fail "the mode of config.toml changed"
cmp -s "$tmp/keys.old" "$keys".before-second-*Z || fail "no copy of authorized_keys"
cmp -s "$tmp/config.old" "$config".before-second-*Z || fail "no copy of config.toml"
[ "$(restarts)" = 1 ] || fail "want one restart, got $(restarts)"
log_has "curl .*--unix-socket $HOME/.local/state/sfy-web/http.sock http://localhost/healthz"
grep '^systemctl --user' "$FAKE_LOG" | grep -qv "XDG_RUNTIME_DIR=/run/user/$(id -u))" && fail "a call lacks XDG_RUNTIME_DIR"

# A second run changes nothing and does not restart.
reset_log
run_am
[ "$rc" = 0 ] || fail "second run exited $rc: $out"
assert_lacks "$out" "^(changed|copy):"
[ "$(restarts)" = 0 ] || fail "second run restarted"
run_am --check
[ "$rc" = 0 ] || fail "--check after a run exited $rc: $out"

# An edit after the copy stays when sfy-web then fails to start.
printf '# edited by hand\n' >>"$config"
touch -d '1 minute' "$config"
cp "$config" "$tmp/config.edited"
cp "$keys" "$tmp/keys.added"
echo down >"$FAKE_STATE/health"
run_am
[ "$rc" = 1 ] || fail "failed start exited $rc, want 1: $out"
assert_has "$out" "changed since the copy $config.before-second-"
cmp -s "$config" "$tmp/config.edited" || fail "the edit is gone"
cmp -s "$keys" "$tmp/keys.added" || fail "authorized_keys changed"

# A sfy-web that does not answer after the append gets config.toml back. The key line stays.
fresh_server
printf 'state_dir = "%s/elsewhere"\n' "$tmp" >"$config"
cp "$config" "$tmp/config.old"
echo down >"$FAKE_STATE/health"
run_am
[ "$rc" = 1 ] || fail "failed start exited $rc, want 1: $out"
assert_has "$out" "config.toml is back as it was before"
cmp -s "$config" "$tmp/config.old" || fail "config.toml was not restored"
grep -qxF "$line" "$keys" || fail "the key line is gone"
[ "$(restarts)" = 2 ] || fail "want two restarts, got $(restarts)"
log_has "--unix-socket $tmp/elsewhere/http.sock"

# Without a copy of this machine, a failed start changes nothing.
fresh_server
printf '%s\n' "$block" >"$config"
cp "$config" "$tmp/config.old"
cp "$config" "$config.before-second-other-20261227T101500Z"
echo down >"$FAKE_STATE/health"
run_am
[ "$rc" = 1 ] || fail "no copy exited $rc, want 1: $out"
assert_has "$out" "no copy exists"
cmp -s "$config" "$tmp/config.old" || fail "config.toml changed without a copy"

# A run whose restart fails is finished by the next run, which adds nothing.
fresh_server
: >"$FAKE_STATE/restart-fails"
run_am
[ "$rc" = 1 ] || fail "failed restart exited $rc, want 1: $out"
rm "$FAKE_STATE/restart-fails"
reset_log
run_am
[ "$rc" = 0 ] || fail "run after a failed restart exited $rc: $out"
assert_lacks "$out" "^(changed|copy):"
[ "$(restarts)" = 1 ] || fail "want one restart, got $(restarts)"

# Another key for the name stops with no change.
reset_log
cp "$keys" "$tmp/keys.added"
cp "$config" "$tmp/config.added"
run_am --key "$other_key"
[ "$rc" = 1 ] || fail "another key exited $rc, want 1: $out"
assert_has "$out" "already has another key for second"
cmp -s "$keys" "$tmp/keys.added" || fail "authorized_keys changed"
cmp -s "$config" "$tmp/config.added" || fail "config.toml changed"
[ "$(restarts)" = 0 ] || fail "another key restarted"

# Bad values are usage errors.
for_each_bad() {
	run_am "$1" "$2"
	[ "$rc" = 2 ] || fail "$1 $2 exited $rc, want 2: $out"
}
for_each_bad --label 'say "hi"'
for_each_bad --label 'back\slash'
for_each_bad --label "two
lines"
for_each_bad --label 12345678901234567890123456789012345678901
for_each_bad --name Second
for_each_bad --key short
run_am --label åååååååååååååååååååååååååååååååååååååååå --check
[ "$rc" != 2 ] || fail "a label of 40 characters was refused: $out"

printf 'add-machine: ok\n'
