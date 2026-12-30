#!/bin/sh
# Test vps/here.sh: it runs the setup scripts of a machine in order, and reaches the first lead
# from the page or from this terminal. Stand-ins take the place of the other scripts of vps/.
set -eu
# shellcheck source=harness.sh
. "$(dirname "$0")/harness.sh"

HOME=$tmp/home
export HOME
unset XDG_RUNTIME_DIR

clone=$tmp/clone
mkdir -p "$clone/vps"
cp -R "$repo/lib" "$clone/"
cp "$repo/vps/here.sh" "$clone/vps/"
# Each stand-in logs its call and exits with the content of $FAKE_STATE/rc-NAME, or 0. --check
# calls read rc-NAME--check. The first call of node-link also keeps its stdin.
for name in firewall host-setup ssh-harden factory-tools agent-tools git-identity node-link \
	self-update web-layer first-factory; do
	cat >"$clone/vps/$name.sh" <<EOF
printf '%s %s\n' $name "\$*" >>"\$FAKE_LOG"
case $name\$1 in node-link--link) cat >"\$FAKE_STATE/stdin" ;; esac
mode=
[ "\$1" != --check ] || mode=--check
exit "\$(cat "\$FAKE_STATE/rc-$name\$mode" 2>/dev/null || echo 0)"
EOF
done

secret=abcdefghijklmnopqrstuvwxyzABCDEFGHIJ012345_
url=https://sfy.example.com

# fresh: a machine that is not from Oracle, with an SSH key and a terminal.
fresh() {
	reset_state
	rm -rf "$HOME"
	mkdir -p "$HOME/.ssh" "$HOME/.local/bin" "$HOME/work" "$HOME/.sfy/factories/lfy-work" \
		"$LAGOM_ROOT/sys/class/dmi/id" "$LAGOM_ROOT/dev/pts"
	echo "ssh-ed25519 AAAAfake placeholder" >"$HOME/.ssh/authorized_keys"
	cp "$repo/test/fixtures/home-bin/lfy" "$repo/test/fixtures/home-bin/lagom-lead" "$HOME/.local/bin/"
	: >"$LAGOM_ROOT/dev/tty"
	: >"$LAGOM_ROOT/dev/pts/3"
}

here() {
	rc=0
	out=$(printf '%s\n' "$secret" | sh "$clone/vps/here.sh" --link "$url" --name second \
		--label "Second user" --factory work 2>&1) || rc=$?
}

calls() {
	grep -Ev '^(sudo|lfy|lagom-lead|ps|tmux) ' "$FAKE_LOG" | sed 's/ $//'
}

steps="factory-tools
agent-tools --no-check
git-identity --machine second --name Second user
node-link --link $url
node-link --start --link $url
self-update --install
web-layer --factory work
first-factory --factory work"

# A machine that is not from Oracle runs to the end without the firewall check, also again.
fresh
echo 1 >"$FAKE_STATE/rc-firewall"
for run in first second; do
	reset_log
	here
	[ "$rc" = 0 ] || fail "the $run run exited $rc: $out"
	[ "$(calls)" = "host-setup
ssh-harden
$steps" ] || fail "wrong steps of the $run run: $(calls)"
	assert_has "$out" "^note: this machine is not from Oracle"
	assert_has "$out" "^DONE. Open the Machines page. It shows the factory second-lfy-work.$"
done
log_has "^sudo sh .*/.local/share/lagom-vps/vps/host-setup.sh$"
[ "$(cat "$FAKE_STATE/stdin")" = "$secret" ] || fail "node-link got no secret"
log_lacks "$secret"
assert_lacks "$out" "$secret"

# Oracle's machine gets the firewall check. Without a key, SSH stays as it is.
fresh
echo OracleCloud.com >"$LAGOM_ROOT/sys/class/dmi/id/chassis_asset_tag"
rm "$HOME/.ssh/authorized_keys"
here
[ "$rc" = 0 ] || fail "Oracle without a key exited $rc: $out"
[ "$(calls)" = "firewall
host-setup
$steps" ] || fail "wrong steps: $(calls)"
assert_has "$out" "^note: .*authorized_keys holds no key"

# A step that fails stops the run.
fresh
echo 1 >"$FAKE_STATE/rc-factory-tools"
here
[ "$rc" = 1 ] || fail "a failed step exited $rc: $out"
assert_has "$out" "^Paste the line again. The setup goes on where it stopped.$"
log_lacks "^agent-tools "

# A lead that needs a person, with a pane: the page reaches it.
fresh
echo 3 >"$FAKE_STATE/rc-first-factory"
here
[ "$rc" = 0 ] || fail "a lead with a pane exited $rc: $out"
assert_has "$out" "^DONE. Open the Machines page. The factory second-lfy-work asks for the Claude login in its Terminal tab.$"
log_has "^lagom-lead capture --lines 1 \(in $HOME/work\)$"
log_lacks "^tmux "

# Without a pane, the lead opens in this terminal, under the terminal's own device name.
echo 3 >"$FAKE_STATE/capture-rc"
here
[ "$rc" = 0 ] || fail "a lead without a pane exited $rc: $out"
assert_has "$out" "^The lead of lfy-work needs an answer. Log in to Claude here.$"
assert_has "$out" "press Ctrl-b, then d"
log_has "^tmux new-session -s lfy-work-first "
log_has "^lfy in-place \(in $HOME/work\)$"
[ "$(cat "$FAKE_STATE/tmux-stdin")" = "$LAGOM_ROOT/dev/pts/3" ] || fail "tmux got another stdin"

# A lead that stays not ready after the terminal stops the run.
echo 1 >"$FAKE_STATE/rc-first-factory--check"
here
[ "$rc" = 1 ] || fail "a waiting lead exited $rc: $out"
log_has "^tmux attach -t lfy-work-first$"

# Without a terminal, the script prints the command.
for terminal in "no name" closed; do
	fresh
	echo 3 >"$FAKE_STATE/rc-first-factory"
	echo 3 >"$FAKE_STATE/capture-rc"
	case $terminal in
	"no name") echo '?' >"$FAKE_STATE/tty" ;;
	# A folder does not open for writing.
	closed) rm "$LAGOM_ROOT/dev/tty" && mkdir "$LAGOM_ROOT/dev/tty" ;;
	esac
	here
	[ "$rc" = 3 ] || fail "$terminal exited $rc, want 3: $out"
	assert_has "$out" "^        tmux new-session -s lfy-work-first 'cd \"\\\$HOME/work\" "
	assert_lacks "$out" "Paste the line again"
	log_lacks "^tmux (new-session|attach) "
done

# Without lfy, the factory has the folder's name and sfy runs the lead.
fresh
rm "$HOME/.local/bin/lfy"
echo 3 >"$FAKE_STATE/rc-first-factory"
echo 3 >"$FAKE_STATE/capture-rc"
mkdir "$HOME/.sfy/factories/work"
here
[ "$rc" = 0 ] || fail "a lead without lfy exited $rc: $out"
log_has "^sfy factory-folder --check \(in $HOME/work\)$"
log_has "^tmux new-session -s work-first "
log_has "^sfy in-place \(in $HOME/work\)$"
log_lacks "^lfy "
assert_has "$out" "^The lead of work needs an answer. Log in to Claude here.$"
assert_has "$out" "^DONE. Open the Machines page. It shows the factory second-work.$"

printf 'here: ok\n'
