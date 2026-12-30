#!/bin/sh
# Test vps/self-update.sh: a machine takes new scripts and a new sfy-web by itself, and keeps
# the old sfy-web when the new one is bad.
set -eu
real_git=$(command -v git)
# shellcheck source=harness.sh
. "$(dirname "$0")/harness.sh"

HOME=$tmp/home
export HOME
unset XDG_RUNTIME_DIR
# The scripts come from a local repository with the real git. The server's commands and a
# sudo that leaves a mark lie in front of the fakes.
mkdir "$tmp/bin"
ln -s "$real_git" "$tmp/bin/git"
printf '#!/bin/sh\ntouch "%s/sudo-called"\n' "$tmp" >"$tmp/bin/sudo"
# The commands of the server expand their variables when they run.
# shellcheck disable=SC2016
printf '#!/bin/sh\ncp "%s/.local/state/lagom-vps/update.json" "$FAKE_STATE/during"\ncat "$FAKE_STATE/version"\n' \
	"$HOME" >"$tmp/bin/sfy-web-version"
# shellcheck disable=SC2016
printf '#!/bin/sh\ncat "$FAKE_STATE/offer"\n' >"$tmp/bin/sfy-web-binary"
chmod 755 "$tmp/bin/sudo" "$tmp/bin/sfy-web-version" "$tmp/bin/sfy-web-binary"
PATH=$tmp/bin:$PATH
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0="url.$tmp/remote.insteadOf" \
	GIT_CONFIG_VALUE_0=https://github.com/JacobJNilsson/lagom-vps
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@localhost GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@localhost
mkdir "$tmp/remote"
cp -R "$repo/lib" "$repo/vps" "$tmp/remote/"
git -C "$tmp/remote" init -q -b main
git -C "$tmp/remote" add .
git -C "$tmp/remote" commit -qm first

share=$HOME/.local/share/lagom-vps
state=$HOME/.local/state/lagom-vps
bin=$HOME/.local/bin/sfy-web

# machine: a linked machine with the newest scripts, an old sfy-web and a running agent. The
# server offers the old file.
machine() {
	reset_state
	rm -rf "$HOME"
	mkdir -p "$HOME/.local/bin" "$HOME/.config/sfy-web" "$HOME/.config/lagom-vps" "$share" \
		"$FAKE_STATE/hosts/ubuntu@203.0.113.10"
	git -C "$tmp/remote" rev-parse HEAD >"$share/commit"
	printf 'host = "ubuntu@203.0.113.10"\n' >"$HOME/.config/sfy-web/agent.toml"
	printf '#!/bin/sh\n# old\n' >"$bin"
	chmod 755 "$bin"
	cp "$bin" "$tmp/old"
	touch -d 2020-01-01 "$bin" "$HOME/.config/sfy-web/agent.toml"
	: >"$FAKE_STATE/svc-sfy-web-agent.service"
	touch -d 2021-01-01 "$FAKE_STATE/started-sfy-web-agent.service"
	cp "$tmp/old" "$FAKE_STATE/offer"
	version
}

# version [AGE [KIND [SHA [SIZE]]]]: the server's answer about the offered file.
version() {
	printf '%s %s %s %s\n' "${3:-$(sha256sum "$FAKE_STATE/offer" | cut -d' ' -f1)}" \
		"${2:-linux/arm64}" "${4:-$(wc -c <"$FAKE_STATE/offer")}" "${1:-900}" >"$FAKE_STATE/version"
}

# offer LINE: the server offers a script that ends with LINE.
offer() {
	printf '#!/bin/sh\n%s\n' "$1" >"$FAKE_STATE/offer"
	version
}

# update ARG...: one run. The link of the agent is up at the first look.
update() {
	echo "90 est" >"$FAKE_STATE/link"
	run_update "$@"
}

# update_without_link: one run in which the agent gets no link.
update_without_link() {
	: >"$FAKE_STATE/link"
	run_update
}

run_update() {
	rc=0
	out=$(sh "$repo/vps/self-update.sh" "$@" 2>&1) || rc=$?
}

result() {
	assert_has "$(cat "$state/update.json")" "\"result\":\"$1\""
}

# kept: sfy-web is the old file, and nothing restarted the agent.
kept() {
	cmp -s "$bin" "$tmp/old" || fail "sfy-web changed: $out"
	[ ! -e "$bin.new" ] || fail "sfy-web.new stayed"
	log_lacks "^systemctl --user (start|restart) sfy-web"
}

# The same SHA-256 changes nothing. The server is asked with the agent's key and pinned host.
machine
update
[ "$rc" = 0 ] || fail "a current machine exited $rc: $out"
result current
assert_has "$(cat "$FAKE_STATE/during")" '"result":"running"'
kept
log_lacks "sfy-web-binary"
for option in "-T -F none" StrictHostKeyChecking=yes "UserKnownHostsFile=$HOME/.config/sfy-web/known_hosts" \
	BatchMode=yes IdentitiesOnly=yes "IdentityFile=$HOME/.config/sfy-web/id_ed25519" ConnectTimeout= "-p 22"; do
	assert_has "$(cat "$FAKE_STATE/ssh-argv")" "$option"
done

# A new file waits until it is 900 seconds old. Then it is swapped in and the agent restarts.
machine
offer "# new"
version 899
update
[ "$rc" = 0 ] || fail "a fresh file exited $rc: $out"
result current
assert_has "$out" "a new version comes in a few minutes"
kept
version 900
update
[ "$rc" = 0 ] || fail "a new file exited $rc: $out"
result updated
cmp -s "$bin" "$FAKE_STATE/offer" || fail "sfy-web is not the new one"
cmp -s "$bin.prev" "$tmp/old" || fail "sfy-web.prev is not the old one"
[ ! -e "$state/pending" ] || fail "the swap stayed pending"
log_has "^systemctl --user restart sfy-web-agent.service "

# A file that fails a check leaves sfy-web as it was.
for bad in sha size run; do
	machine
	offer "# new"
	case $bad in
	sha) version 900 linux/arm64 "$(printf '%064d' 0)" ;;
	size) version 900 linux/arm64 "" 1 ;;
	run) offer "exit 1" ;;
	esac
	update
	[ "$rc" = 1 ] || fail "a bad $bad exited $rc, want 1: $out"
	result failed
	kept
done

# A link that does not come up puts the old file back. The third failure ends the tries of
# this file, also after the server offered another one.
machine
offer "# broken link"
for try in 1 2 3; do
	# The agent runs since long before this try, as it does between two runs of the timer.
	touch -d 2021-01-01 "$FAKE_STATE/started-sfy-web-agent.service"
	update_without_link
	[ "$rc" = 1 ] || fail "try $try exited $rc, want 1: $out"
	cmp -s "$bin" "$tmp/old" || fail "try $try left the new file"
done
[ "$(grep -c '^systemctl --user restart sfy-web' "$FAKE_LOG")" = 6 ] || fail "want a restart for each swap and way back"
reset_log
update
result skipped
log_lacks "sfy-web-binary"
cp "$FAKE_STATE/offer" "$tmp/broken"
offer "# other"
update
result updated
cp "$tmp/broken" "$FAKE_STATE/offer"
version
update
result skipped

# A power cut after the swap: the next run still wants the link, else the old file comes back.
machine
cp "$bin" "$bin.prev"
mkdir -p "$state"
printf '#!/bin/sh\n# unconfirmed\n' >"$bin"
sha256sum "$bin" | cut -d' ' -f1 >"$state/pending"
update_without_link
result failed
cmp -s "$bin" "$tmp/old" || fail "the unconfirmed file stayed"

# A server without the command and another kind of machine change nothing.
for server in old kind; do
	machine
	offer "# new"
	if [ "$server" = old ]; then
		echo "bridge: ready" >"$FAKE_STATE/version"
	else
		version 900 linux/amd64
	fi
	update
	[ "$rc" = 0 ] || fail "the $server server exited $rc: $out"
	result skipped
	kept
	log_lacks "sfy-web-binary"
done

# The file no-update stops the run of the timer, and not --now.
machine
offer "# new"
: >"$HOME/.config/lagom-vps/no-update"
update
result skipped
assert_has "$out" "automatic updates are off"
kept
log_lacks "^ssh "
update --now
result updated

# --check and --dry-run change nothing.
machine
offer "# new"
update --check
[ "$rc" = 1 ] || fail "--check exited $rc, want 1: $out"
assert_has "$out" "^MISSING: sfy-web is the same"
assert_lacks "$out" "^update: (running|failed)"
update --dry-run
[ "$rc" = 0 ] || fail "--dry-run exited $rc: $out"
kept
[ ! -e "$state" ] || fail "--check or --dry-run wrote a state"

# A new commit installs the scripts and runs the new self-update.sh once.
machine
update
sed -i 's/^set -eu$/&\necho new-script-ran/' "$tmp/remote/vps/self-update.sh"
git -C "$tmp/remote" commit -qam second
update
[ "$rc" = 0 ] || fail "a new commit exited $rc: $out"
[ "$(printf '%s\n' "$out" | grep -c '^new-script-ran$')" = 1 ] || fail "want one run of the new script: $out"
cmp -s "$share/vps/self-update.sh" "$tmp/remote/vps/self-update.sh" || fail "the scripts are not installed"
[ "$(cat "$share/commit")" = "$(git -C "$tmp/remote" rev-parse HEAD)" ] || fail "wrong installed commit"
result current

# A failed fetch is a note, and the run goes on.
mv "$tmp/remote" "$tmp/away"
update
mv "$tmp/away" "$tmp/remote"
[ "$rc" = 0 ] || fail "a failed fetch exited $rc: $out"
assert_has "$out" "^note: cannot fetch"
result current

# The unit finds the scripts after a power cut between the two renames of an install.
mv "$share" "$share.new"
command=$(sed -n "s|^ExecStart=/bin/sh -c '\(.*\)'$|\1|p" "$HOME/.config/systemd/user/lagom-update.service" |
	sed "s|%h|$HOME|g")
echo "90 est" >"$FAKE_STATE/link"
sh -c "$command" >"$tmp/out" 2>&1 || fail "the unit's command failed: $(cat "$tmp/out")"
[ -f "$share/commit" ] || fail "the scripts are not back"

# --install writes the units and turns the timer on. A second run changes nothing.
machine
update --install
[ "$rc" = 0 ] || fail "--install exited $rc: $out"
log_has "^systemctl --user enable --now lagom-update.timer "
grep -q 'self-update.sh --now' "$HOME/.config/systemd/user/lagom-update-now.service" || fail "no unit for --now"
reset_log
update --install
[ "$rc" = 0 ] || fail "the second --install exited $rc: $out"
assert_lacks "$out" "^changed:"
log_lacks "^systemctl --user (daemon-reload|enable) "

[ ! -e "$tmp/sudo-called" ] || fail "a run called sudo"
printf 'self-update: ok\n'
