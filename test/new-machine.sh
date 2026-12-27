#!/bin/sh
# Test laptop/new-machine.sh: the real remote scripts run on a fake VPS through a fake ssh.
set -eu
# shellcheck source=harness.sh
. "$(dirname "$0")/harness.sh"

script=$repo/laptop/new-machine.sh
export OS_RELEASE="$tmp/os-release"
printf 'ID=ubuntu\nVERSION_ID="24.04"\n' >"$OS_RELEASE"
export FAKE_IPTABLES_FILE="$repo/test/fixtures/iptables-stock.txt"
export FAKE_LAGOM_INSTALL="$repo/test/fixtures/fake-lagom-install.sh"
export FAKE_LAGOM_ROOT_INSTALL="$repo/test/fixtures/fake-lagom-root-install.sh"
export FAKE_LAGOM_APPARMOR="$tmp/bwrap-profile"
echo "profile bwrap {}" >"$FAKE_LAGOM_APPARMOR"
fake_release
# lagom-factory's check reports the gh row, with the text of its requirements function.
export FAKE_CHECK_OUT="$tmp/check.out" FAKE_CHECK_RC=1
printf '%s\n' "MISSING: the gh token lacks the workflow scope" \
	"  fix: gh auth refresh -h github.com -s workflow" >"$FAKE_CHECK_OUT"
# The fake VPS shares this PATH, and a real claude on it would run in place of the fake VPS's.
PATH=$repo/test/fakes:/usr/bin:/bin:/usr/sbin:/sbin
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
	fake_downloads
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
assert_has "$out" "^MISSING: the GitHub CLI"
assert_has "$out" "^MISSING: Claude Code is not installed on the VPS"
assert_has "$out" "^MISSING: no global git identity"
assert_has "$out" "^MISSING: lagom-factory is not cloned"
log_lacks "agent-tools.sh\" '--no-check'|^ssh -t "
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

# A run walks the five steps.
reset_log
run_nm --label "Second user"
[ "$rc" = 0 ] || fail "the run exited $rc: $out"
[ "$(printf '%s\n' "$out" | sed -n 's/^== \([0-9]\) of 5.*/\1/p' | tr -d '\n')" = 12345 ] || fail "wrong steps: $out"
assert_has "$out" "^PERSON: The owner of the Claude account logs in now"
log_has "^ssh -t vps .*claude auth login$"
log_lacks "gh auth login"
assert_has "$out" "^ok: Claude is logged in$"
assert_has "$out" "^note: GitHub is not logged in"
assert_has "$out" "^note: the gh token lacks the workflow scope. GitHub is optional"
assert_has "$out" "^ok: lagom-factory's check passes$"
[ "$(cat "$vps_home/.fake-git-user.name")" = "Second user" ] || fail "the label is not the git name"
order=$(sed -n 's/^ssh vps sh .*\/vps\/\(agent-tools\|git-identity\)\.sh" \(.*\)/\1 \2/p' "$FAKE_LOG")
[ "$order" = "agent-tools '--no-check'
git-identity '--machine' 'second' '--name' 'Second user'
agent-tools '--check' '--gh-optional'" ] || fail "wrong order of the lagom scripts: $order"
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
assert_has "$out" "^note: GitHub is not logged in"

# --github logs in to GitHub and replaces the placeholder identity. The login grants the
# workflow scope, so lagom-factory's check reports nothing.
rm "$FAKE_CHECK_OUT"
FAKE_CHECK_RC=0
reset_log
run_nm --github
[ "$rc" = 0 ] || fail "--github exited $rc: $out"
log_has "^ssh -t vps .*gh auth login .*--scopes workflow$"
log_has "^gh auth setup-git$"
log_lacks "claude auth login"
[ "$(cat "$vps_home/.fake-git-user.name")" = octo-user ] || fail "the identity is not the gh login"

# --no-login stops at each missing login with the line that the owner runs.
fresh_pair
run_nm --no-login
[ "$rc" = 3 ] || fail "--no-login exited $rc, want 3: $out"
assert_has "$out" "^        ssh -t vps claude auth login$"
log_lacks "^ssh -t |claude auth login"
: >"$vps_home/.fake-claude"
run_nm --no-login --github
[ "$rc" = 3 ] || fail "--no-login --github exited $rc, want 3: $out"
assert_has "$out" "^        ssh -t vps gh auth login "
log_lacks "^ssh -t "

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
