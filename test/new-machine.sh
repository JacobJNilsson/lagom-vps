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
fake_release arm64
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
srv_home=$FAKE_STATE/hosts/srv
dropin=$LAGOM_ROOT/etc/ssh/sshd_config.d/10-keys-only.conf
export FAKE_HOSTKEY=AAAAC3NzaC1lZDI1NTE5AAAAIFakeHostKeyForTests

# fresh_pair: a VPS with a key and no host setup, and a server that runs sfy-web.
fresh_pair() {
	reset_state
	mkdir -p "$LAGOM_ROOT/tmp" "$LAGOM_ROOT/etc/ssh" "$vps_home/.ssh" "$srv_home/.local/bin"
	echo "ssh-ed25519 AAAAfake placeholder" >"$vps_home/.ssh/authorized_keys"
	export LAGOM_HOME="$vps_home"
	: >"$FAKE_STATE/svc-netfilter-persistent"
	fake_downloads
	echo "ssh-ed25519 $FAKE_HOSTKEY root@server" >"$LAGOM_ROOT/etc/ssh/ssh_host_ed25519_key.pub"
	cp "$repo/test/fixtures/home-bin/sfy-web" "$srv_home/sfy-web"
	ln -s "$srv_home/sfy-web" "$srv_home/.local/bin/sfy-web"
	: >"$FAKE_STATE/svc-sfy-web.service"
	touch "$FAKE_STATE/started-sfy-web.service"
}

# The link of the agent is up at the first look.
run_nm() {
	echo "90 est" >"$FAKE_STATE/link"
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
assert_has "$out" "^MISSING: the VPS has the server's sfy-web"
assert_has "$out" "^MISSING: sfy-web on the VPS has the layer command"
assert_has "$out" "^MISSING: .*agent.toml names the server"
assert_has "$out" "^MISSING: the folder ~/work exists"
assert_has "$out" "^MISSING: the timer lagom-update.timer is on"
assert_has "$out" "^MISSING: config.toml lists the machine second"
log_lacks "agent-tools.sh\" '--no-check'|^ssh -t |sfy-web\"\.new|node-link.sh\" '--start'"
untouched || fail "--check wrote under the VPS home"
[ -z "$(find "$srv_home/.ssh" "$srv_home/.config" 2>/dev/null)" ] || fail "--check wrote under the server home"
log_has "^ssh vps rm -rf '"
log_lacks "$changes|^systemctl --user (start|restart) "

# --dry-run changes nothing.
reset_log
run_nm --dry-run
[ "$rc" = 0 ] || fail "--dry-run exited $rc: $out"
assert_has "$out" "would run: sudo apt-get update"
untouched || fail "--dry-run wrote under the VPS home"
# untouched sees files only, not a folder or a link.
[ ! -e "$vps_home/work" ] || fail "--dry-run made ~/work"
[ ! -e "$vps_home/.sfy" ] || fail "--dry-run made the factory"
[ ! -e "$dropin" ] || fail "--dry-run wrote the drop-in"
log_lacks "$changes|sfy-web\"\.new|^systemctl --user (start|restart) "
assert_has "$out" "would run: systemctl --user start sfy-web-agent.service"
[ ! -e "$srv_home/.ssh" ] || fail "--dry-run wrote under the server home"

# A run walks the nine steps.
reset_log
run_nm --label "Second user"
[ "$rc" = 0 ] || fail "the run exited $rc: $out"
[ "$(printf '%s\n' "$out" | sed -n 's/^== \([0-9]\) of 9.*/\1/p' | tr -d '\n')" = 123456789 ] || fail "wrong steps: $out"
# The factory holds a link for each file of the installed layer.
layer_files=$(cd "$vps_home/.local/share/sfy-web/layer" && find . -type f | sort)
links=$(cd "$vps_home/.sfy/factories/work/local" && find . -type l | sort)
[ -n "$links" ] || fail "the factory has no layer link"
[ "$links" = "$layer_files" ] || fail "wrong layer links: $links"
assert_has "$out" "^DONE. Open sfy-web. The factory shows as second-work.$"
# The new machine gets plain sfy with the lagom defaults.
grep -qxF "with = [\"$vps_home/src/lagom-factory/defaults\"]" "$vps_home/.sfy/config.toml" || fail "no with line"
[ ! -e "$vps_home/.local/bin/lfy" ] || fail "the new machine got lfy"
log_has "^sfy up \(in $vps_home/work\)$"
log_lacks "^lfy "
cmp -s "$srv_home/sfy-web" "$vps_home/.local/bin/sfy-web" || fail "sfy-web was not copied"
grep -q "sfy-web node second\" ssh-ed25519 AAAA.*0001 " "$srv_home/.ssh/authorized_keys" || fail "no key on the server"
assert_has "$out" "^PERSON: The owner of the Claude account logs in now"
log_has "^ssh -t vps .*claude auth login$"
log_has "sfy-web\"\.new"
log_has "^systemctl --user enable --now lagom-update.timer "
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
log_lacks "^ssh vps .*ssh_host_ed25519_key"
assert_has "$out" "^ok: a new login to the VPS works"
[ -f "$dropin" ] || fail "SSH is not hardened"
[ -f "$vps_home/.local/share/lagom-vps/vps/host-setup.sh" ] || fail "the scripts are not on the VPS"
[ -z "$(ls -A "$LAGOM_ROOT/tmp")" ] || fail "the control folder stayed"

# A second run changes nothing: no file, no copy of the binary and no restart. It keeps the
# scripts that an update run marked with ok as lagom-vps.old.
: >"$vps_home/.local/share/lagom-vps/ok"
reset_log
run_nm --label "Second user"
[ "$rc" = 0 ] || fail "the second run exited $rc: $out"
[ -e "$vps_home/.local/share/lagom-vps.old/ok" ] || fail "the scripts with ok are not in lagom-vps.old"
assert_lacks "$out" "^changed:"
log_lacks "sfy-web\"\.new|^systemctl --user (start|restart) |^tmux "

# --check on a set-up pair passes and runs the scripts of this clone.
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

# A host key that the VPS sees and the server does not show stops before the server changes.
# So does a server that the VPS cannot reach. --server-address names another address.
fresh_pair
echo "ssh-ed25519 AAAAotherkey root@server" >"$LAGOM_ROOT/etc/ssh/ssh_host_ed25519_key.pub"
run_nm --server-address 203.0.113.99
[ "$rc" = 1 ] || fail "another host key exited $rc, want 1: $out"
assert_has "$out" "host key that the VPS sees at 203.0.113.99:22 differs"
log_has "^ssh-keyscan -t ed25519 -p 22 203.0.113.99$"
log_lacks "server/|node-link"
[ ! -e "$srv_home/.ssh" ] || fail "the server changed"
: >"$FAKE_STATE/keyscan-down"
run_nm
[ "$rc" = 1 ] || fail "no keyscan answer exited $rc, want 1: $out"
assert_has "$out" "cannot reach SSH on the server at 203.0.113.10:22"

# A lead that does not start opens in tmux on the VPS, where plain sfy runs it in place.
fresh_pair
: >"$FAKE_STATE/lead-fails"
run_nm
[ "$rc" = 0 ] || fail "a lead that needs an answer exited $rc: $out"
log_has "^ssh -t vps tmux new-session -s work-first "
log_has "^sfy in-place "
assert_has "$out" "^DONE\."

# A VPS with lfy keeps it: lfy starts the factory and its lead, and the name starts with lfy-.
fresh_pair
: >"$FAKE_STATE/lead-fails"
mkdir -p "$vps_home/.local/bin"
cp "$repo/test/fixtures/home-bin/lfy" "$vps_home/.local/bin/"
run_nm
[ "$rc" = 0 ] || fail "a VPS with lfy exited $rc: $out"
log_has "^lfy up "
log_has "^ssh -t vps tmux new-session -s lfy-work-first "
log_has "^lfy in-place "
assert_has "$out" "^DONE. Open sfy-web. The factory shows as second-lfy-work.$"
[ "$(readlink "$vps_home/.local/bin/lfy")" = "$vps_home/src/lagom-factory/bin/lfy" ] || fail "lfy is gone"

# With --no-login, the command opens no terminal and prints the line that a person runs.
fresh_pair
: >"$FAKE_STATE/lead-fails"
: >"$vps_home/.fake-claude"
run_nm --no-login
[ "$rc" = 3 ] || fail "--no-login with a lead exited $rc, want 3: $out"
assert_has "$out" "^        ssh -t vps 'tmux new-session -s work-first "
log_lacks "^ssh -t |^tmux new-session"

# A session that is there is opened again. A lead that stays not ready stops the command.
rm "$FAKE_STATE/lead-fails"
: >"$FAKE_STATE/lead-waits"
: >"$FAKE_STATE/tmux-work-first"
reset_log
run_nm
[ "$rc" = 1 ] || fail "a waiting lead exited $rc, want 1: $out"
assert_has "$out" "^PERSON: The lead of work needs an answer in its terminal.$"
log_has "^ssh -t vps tmux attach -t work-first$"
log_lacks "^tmux new-session"

printf 'new-machine: ok\n'
