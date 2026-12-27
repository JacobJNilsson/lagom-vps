#!/bin/sh
# Test laptop/new-machine.sh: the real remote scripts run on a fake VPS through a fake ssh.
set -eu
# shellcheck source=harness.sh
. "$(dirname "$0")/harness.sh"

script=$repo/laptop/new-machine.sh
export OS_RELEASE="$tmp/os-release"
printf 'ID=ubuntu\nVERSION_ID="24.04"\n' >"$OS_RELEASE"
export FAKE_IPTABLES_FILE="$repo/test/fixtures/iptables-stock.txt"
HOME=$tmp/laptop
export HOME
mkdir -p "$HOME"

vps_home=$FAKE_STATE/hosts/vps
dropin=$LAGOM_ROOT/etc/ssh/sshd_config.d/10-keys-only.conf

# fresh_pair: a VPS with a key and no host setup, and a server.
fresh_pair() {
	reset_state
	mkdir -p "$LAGOM_ROOT/tmp" "$vps_home/.ssh" "$FAKE_STATE/hosts/srv"
	echo "ssh-ed25519 AAAAfake placeholder" >"$vps_home/.ssh/authorized_keys"
	export LAGOM_HOME="$vps_home"
	: >"$FAKE_STATE/svc-netfilter-persistent"
}

run_nm() {
	rc=0
	out=$(sh "$script" --vps vps --server srv --name second --factory work "$@" 2>&1) || rc=$?
}

# untouched: the VPS home holds only the key.
untouched() {
	[ "$(cd "$vps_home" && find . -type f)" = ./.ssh/authorized_keys ]
}

changes='^apt-get (update|install)|reload ssh'

# A bad value fails before any SSH call.
fresh_pair
run_nm --name 'Bad Name'
[ "$rc" = 2 ] || fail "a bad name exited $rc, want 2: $out"
run_nm --factory ../x
[ "$rc" = 2 ] || fail "a bad factory exited $rc, want 2: $out"
run_nm --vps -oProxyCommand=x
[ "$rc" = 2 ] || fail "a login that looks like an option exited $rc, want 2: $out"
log_lacks "^ssh "

# --check on a fresh VPS runs every check, writes nothing and removes its temporary folder.
run_nm --check
[ "$rc" = 1 ] || fail "fresh --check exited $rc, want 1: $out"
assert_has "$out" "^MISSING: unattended-upgrades"
assert_has "$out" "^MISSING: sshd does not show passwordauthentication no"
untouched || fail "--check wrote under the VPS home"
log_has "^ssh vps rm -rf '"
log_lacks "$changes"

# --dry-run changes nothing.
reset_log
run_nm --dry-run
[ "$rc" = 0 ] || fail "--dry-run exited $rc: $out"
assert_has "$out" "would run: sudo apt-get update"
untouched || fail "--dry-run wrote under the VPS home"
[ ! -e "$dropin" ] || fail "--dry-run wrote the drop-in"
log_lacks "$changes"

# A run walks the three steps.
run_nm
[ "$rc" = 0 ] || fail "the run exited $rc: $out"
[ "$(printf '%s\n' "$out" | sed -n 's/^== \([0-9]\) of 3.*/\1/p' | tr -d '\n')" = 123 ] || fail "wrong steps: $out"
assert_has "$out" "^note: host key of the VPS: ssh-ed25519 SHA256:received-by-client$"
log_lacks "ssh_host_ed25519_key"
assert_has "$out" "^ok: a new login to the VPS works"
[ -f "$dropin" ] || fail "SSH is not hardened"
[ -f "$vps_home/.local/share/lagom-vps/vps/host-setup.sh" ] || fail "the scripts are not on the VPS"
[ -z "$(ls -A "$LAGOM_ROOT/tmp")" ] || fail "the control folder stayed"

# --check on a set-up VPS passes and runs the scripts of this clone.
echo 'echo stale-marker' >"$vps_home/.local/share/lagom-vps/vps/host-setup.sh"
run_nm --check
[ "$rc" = 0 ] || fail "--check after a run exited $rc: $out"
assert_lacks "$out" "stale-marker"

# A missing server login stops before any change on the VPS.
fresh_pair
: >"$FAKE_STATE/ssh-down-srv"
run_nm
[ "$rc" = 1 ] || fail "no server login exited $rc, want 1: $out"
assert_has "$out" "no working login named srv. Nothing was changed."
log_lacks "tar |sudo"

# Different architectures stop.
fresh_pair
echo x86_64 >"$FAKE_STATE/hosts/srv/.fake-arch"
run_nm
[ "$rc" = 1 ] || fail "different architectures exited $rc, want 1: $out"
assert_has "$out" "they must be the same"
log_lacks "tar |sudo"

# A failed new login after ssh-harden.sh removes the drop-in.
fresh_pair
: >"$FAKE_STATE/login-fails-vps"
run_nm
[ "$rc" = 1 ] || fail "a failed new login exited $rc, want 1: $out"
assert_has "$out" "a new login to the VPS failed"
[ ! -e "$dropin" ] || fail "the drop-in stayed"
log_has "systemctl reload ssh"

# A failed undo names the file that is left to remove. The drop-in is current after the first
# run, so ssh-harden.sh reloads nothing and only the undo does.
fresh_pair
run_nm
: >"$FAKE_STATE/login-fails-vps"
: >"$FAKE_STATE/reload-fails"
run_nm
[ "$rc" = 1 ] || fail "a failed undo exited $rc, want 1: $out"
assert_has "$out" "undo failed too. On the VPS, remove /etc/ssh/sshd_config.d/10-keys-only.conf"

printf 'new-machine: ok\n'
