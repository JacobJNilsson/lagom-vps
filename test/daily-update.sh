#!/bin/sh
# Test the daily parts of vps/self-update.sh: sfy, lagom-factory, the web layer and the restart
# of the factories.
set -eu
real_git=$(command -v git)
real_date=$(command -v date)
# shellcheck source=harness.sh
. "$(dirname "$0")/harness.sh"

HOME=$tmp/home
export HOME TZ=UTC0 OS_RELEASE="$tmp/os-release"
unset XDG_RUNTIME_DIR
printf 'ID=ubuntu\nVERSION_ID="24.04"\n' >"$OS_RELEASE"
# No scripts to fetch, so each run goes on with the ones of this repo.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0="url.$tmp/none.insteadOf" \
	GIT_CONFIG_VALUE_0=https://github.com/JacobJNilsson/lagom-vps
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@localhost GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@localhost

# The real git, a clock that the test sets, a ps that knows the sfy processes and a sudo that
# leaves a mark.
mkdir "$tmp/bin"
ln -s "$real_git" "$tmp/bin/git"
# shellcheck disable=SC2016
printf '#!/bin/sh\ncase " $* " in *" -d "*) exec %s "$@" ;; esac\nexec %s -d "@$(cat "$FAKE_STATE/now")" "$@"\n' \
	"$real_date" "$real_date" >"$tmp/bin/date"
# shellcheck disable=SC2016
printf '#!/bin/sh\nfor pid; do :; done\ncat "$FAKE_STATE/comm-$pid" 2>/dev/null\n' >"$tmp/bin/ps"
printf '#!/bin/sh\ntouch "%s/sudo-called"\n' "$tmp" >"$tmp/bin/sudo"
chmod 755 "$tmp/bin/date" "$tmp/bin/ps" "$tmp/bin/sudo"
PATH=$tmp/bin:$PATH

state=$HOME/.local/state/lagom-vps
sfy_bin=$HOME/.local/bin/sfy
lagom=$HOME/src/lagom-factory
day=$("$real_date" -d '2026-03-10 00:00' +%s)

# The repo of lagom-factory, whose installers do nothing.
mkdir -p "$tmp/origin/machine"
echo : >"$tmp/origin/machine/install.sh"
echo : >"$tmp/origin/install.sh"
git -C "$tmp/origin" init -q -b main
git -C "$tmp/origin" add .
git -C "$tmp/origin" commit -qm first
first=$(git -C "$tmp/origin" rev-parse HEAD)

# sfy_file PATH BODY: a sfy that runs BODY. It hands the factory commands to the file
# factory-command, which the function machine writes.
sfy_file() {
	# shellcheck disable=SC2016
	printf '#!/bin/sh\ncase $1 in factory-folder | restart | lead) exec "$FAKE_STATE/factory-command" sfy "$@" ;; esac\n%s\n' \
		"$2" >"$1"
	chmod 755 "$1"
}

# release BODY: the pinned release holds a sfy that runs BODY.
release() {
	fake_release arm64
	sfy_file "$tmp/release/sfy" "$1"
	tar -czf "$tmp/release/$sfy" -C "$tmp/release" sfy
	(cd "$tmp/release" && sha256sum "$sfy" >checksums.txt)
	rm -rf "$FAKE_STATE/curl-body-github.com"
	fake_downloads
}

# machine: a current machine with two running factories, at 03:10, whose last try was a day
# before.
machine() {
	reset_state
	rm -rf "$HOME"
	mkdir -p "$HOME/.local/bin" "$HOME/.config/lagom-vps" "$state" "$LAGOM_ROOT/usr/local/bin"
	cp "$repo/test/fixtures/home-bin/sfy-web" "$HOME/.local/bin/"
	sh "$HOME/.local/bin/sfy-web" layer install >/dev/null
	sfy_file "$sfy_bin" "echo 0.45.2"
	ln -s "$sfy_bin" "$LAGOM_ROOT/usr/local/bin/sfy"
	claude 2.1.257
	release "echo 0.45.2"
	# The sfy process that a restart starts has the installed version. A file not-ready,
	# no-process or restart-fails that names this version makes its lead not ready, the process
	# end at once, or "restart" fail. A folder with the file .lead-down has no lead that runs.
	cat >"$FAKE_STATE/factory-command" <<'EOF'
#!/bin/sh
command=$1
shift
printf '%s %s (in %s)\n' "$command" "$*" "$PWD" >>"$FAKE_LOG"
! (: >&9) 2>/dev/null || echo "$command holds the lock" >>"$FAKE_LOG"
case $* in
"factory-folder --check") echo "$HOME/.sfy/factories/${PWD##*/}" ;;
restart)
	[ -z "${LAGOM_UPDATE_RESTARTED:-}" ] || echo "$command sees the mark of a restarted run" >>"$FAKE_LOG"
	version=$("$HOME/.local/bin/sfy" --version)
	echo "$version" >"$FAKE_STATE/runs-${PWD##*/}"
	comm=$FAKE_STATE/comm-$(cat "$HOME/.sfy/factories/${PWD##*/}/sfy.pid")
	if [ "$version" = "$(cat "$FAKE_STATE/no-process" 2>/dev/null)" ]; then
		rm -f "$comm"
	else
		echo sfy >"$comm"
	fi
	[ "$version" != "$(cat "$FAKE_STATE/restart-fails" 2>/dev/null)" ] || exit 1
	;;
"lead status --ready")
	runs=$(cat "$FAKE_STATE/runs-${PWD##*/}" 2>/dev/null)
	if [ -e .lead-down ] || { [ -n "$runs" ] && [ "$runs" = "$(cat "$FAKE_STATE/not-ready" 2>/dev/null)" ]; }; then
		echo "not ready"
	else
		echo ready
	fi
	;;
esac
EOF
	chmod 755 "$FAKE_STATE/factory-command"
	# shellcheck disable=SC2016
	printf '#!/bin/sh\nexec "$FAKE_STATE/factory-command" lfy "$@"\n' >"$HOME/.local/bin/lfy"
	chmod 755 "$HOME/.local/bin/lfy"
	pid=10
	for name in one two; do
		mkdir -p "$HOME/$name" "$HOME/.sfy/factories/$name"
		pid=$((pid + 1))
		echo "$pid" >"$HOME/.sfy/factories/$name/sfy.pid"
		echo sfy >"$FAKE_STATE/comm-$pid"
		printf '%s\n' "$HOME/$name" >>"$HOME/.config/lagom-vps/autostart"
	done
	git -C "$tmp/origin" reset -q --hard "$first"
	git clone -q "$tmp/origin" "$lagom"
	at 3
	echo $((day + 3 * 3600 - 86400)) >"$state/daily"
}

claude() {
	printf '#!/bin/sh\necho "%s (Claude Code)"\n' "$1" >"$HOME/.local/bin/claude"
	chmod 755 "$HOME/.local/bin/claude"
}

# old_sfy: the installed sfy is older than the pin.
old_sfy() {
	sfy_file "$sfy_bin" "echo 0.40.0"
}

# at HOURS: the clock shows HOURS after the start of the test day.
at() {
	echo $((day + $1 * 3600)) >"$FAKE_STATE/now"
}

# new_commit: lagom-factory gets a commit.
new_commit() {
	git -C "$tmp/origin" commit -qm next --allow-empty
}

# commit: the commit of the machine's clone.
commit() {
	git -C "$lagom" rev-parse HEAD
}

# new_layer: the next install of the web layer changes it.
new_layer() {
	rm -r "$HOME/.local/share/sfy-web"
}

update() {
	reset_log
	rc=0
	out=$(sh "$repo/vps/self-update.sh" "$@" 2>&1) || rc=$?
}

# entry PART RESULT: update.json says that PART ended with RESULT.
entry() {
	grep -q "\"$1\":{[^}]*\"result\":\"$2\"" "$state/update.json" ||
		fail "want $1 $2 in $(cat "$state/update.json"): $out"
}

idle() {
	log_lacks "^(curl|lfy) |^sfy-web layer install"
}

restarts() {
	grep -c "^lfy restart (in $HOME/$1)\$" "$FAKE_LOG" || true
}

# Outside the hours nothing of the daily parts runs, except with --now.
machine
new_layer
at 12
echo $((day + 3 * 3600)) >"$state/daily"
update
[ "$rc" = 0 ] || fail "a run by day exited $rc: $out"
idle
update --now
[ "$rc" = 0 ] || fail "--now exited $rc: $out"
entry layer updated

# A night has one try. A last try of more than 26 hours ago allows one at any hour.
machine
update
entry layer current
at 4
update
idle
at $((24 + 5))
update
idle
at $((24 + 6))
update
log_has "^sfy-web layer install"

# The first run of a machine records the time and leaves the parts to the next night.
machine
rm "$state/daily"
new_layer
at 14
update
[ "$rc" = 0 ] || fail "a first run exited $rc: $out"
idle
at 27
update
entry layer updated
entry restart updated

# The switch for automatic updates also turns the daily parts off, except with --now.
machine
: >"$HOME/.config/lagom-vps/no-update"
update
idle
update --now
entry layer current

# Without a change no factory restarts.
machine
update
[ "$rc" = 0 ] || fail "a current machine exited $rc: $out"
entry lagom-factory current
entry restart current
log_lacks "^lfy "

# A change restarts each running factory in its own scope. A stopped factory stays stopped.
machine
new_commit
rm "$FAKE_STATE/comm-11"
export LAGOM_UPDATE_RESTARTED=1
update 9>"$tmp/inherited-lock"
unset LAGOM_UPDATE_RESTARTED
[ "$rc" = 0 ] || fail "a new commit exited $rc: $out"
entry lagom-factory updated
entry restart updated
[ "$(restarts one) $(restarts two)" = "0 1" ] || fail "wrong restarts: $(cat "$FAKE_LOG")"
log_has "^systemd-run --user --scope .*--unit=lagom-restart-two-[0-9]+ lfy restart "
log_lacks "holds the lock|mark of a restarted run"
[ ! -e "$state/restart-due" ] || fail "the restart is still due"

# A machine without lfy restarts its factories with sfy.
machine
rm "$HOME/.local/bin/lfy"
new_commit
update
[ "$rc" = 0 ] || fail "a new commit without lfy exited $rc: $out"
entry restart updated
log_has "^systemd-run --user --scope .*--unit=lagom-restart-two-[0-9]+ sfy restart "
log_has "^sfy restart \(in $HOME/one\)$"
log_lacks "^lfy "

# A factory whose lead does not run is left alone, and only its restart stays due. It is not the
# first restart of the change, so its failure does not count as the first one, and new versions
# that another factory runs stay.
machine
old_sfy
new_commit
touch "$HOME/one/.lead-down"
update
[ "$(restarts one) $(restarts two)" = "0 1" ] || fail "wrong restarts: $(cat "$FAKE_LOG")"
assert_has "$out" "the restart waits for: one"
rm "$HOME/one/.lead-down"
echo 0.45.2 >"$FAKE_STATE/not-ready"
at 27
update
[ "$(restarts one) $(restarts two)" = "1 0" ] || fail "wrong restarts: $(cat "$FAKE_LOG")"
assert_has "$out" "no ready lead after the restart of: one"
[ "$("$sfy_bin" --version)" = 0.45.2 ] || fail "a sfy that a factory runs was put back"
[ "$(commit)" != "$first" ] || fail "a commit that a factory runs was put back"
[ ! -e "$state/restart-due" ] || fail "the restart is still due"

# A change while a restart waits restarts every factory again.
machine
new_layer
touch "$HOME/one/.lead-down"
update
rm "$HOME/one/.lead-down"
new_layer
at 27
update
[ "$(restarts one) $(restarts two)" = "1 1" ] || fail "wrong restarts: $(cat "$FAKE_LOG")"

# A first factory whose restart fails, loses its sfy process or gets no ready lead stops the
# restarts, and no later night tries them again.
for failure in not-ready no-process restart-fails; do
	machine
	new_layer
	echo 0.45.2 >"$FAKE_STATE/$failure"
	update
	[ "$rc" = 1 ] || fail "$failure: a failed restart exited $rc, want 1: $out"
	[ "$(restarts one) $(restarts two)" = "1 0" ] || fail "$failure: wrong restarts: $(cat "$FAKE_LOG")"
	entry restart failed
	assert_has "$out" "the lead of one did not get ready, so no other factory restarted"
	at 27
	update
	entry restart current
done

# A new sfy replaces an older one, and keeps it in sfy.prev.
machine
old_sfy
update
[ "$rc" = 0 ] || fail "a new sfy exited $rc: $out"
entry sfy updated
entry restart updated
[ "$("$sfy_bin" --version) $("$sfy_bin.prev" --version)" = "0.45.2 0.40.0" ] || fail "wrong sfy files"

# An old Claude Code skips sfy, and the other parts go on.
machine
old_sfy
claude 2.1.256
new_commit
update
[ "$rc" = 0 ] || fail "an old claude exited $rc: $out"
entry sfy skipped
assert_has "$out" "Claude Code 2.1.256 is older than 2.1.257"
entry lagom-factory updated
entry restart updated
log_lacks "^curl "

# Without the link, sfy needs a person, because the link takes sudo.
machine
old_sfy
rm "$LAGOM_ROOT/usr/local/bin/sfy"
update
entry sfy "needs a person"
log_lacks "^curl "

# A new sfy that does not run is put back, and the failed part does not stop the next ones.
machine
old_sfy
new_commit
release "exit 1"
update
[ "$rc" = 1 ] || fail "a broken sfy exited $rc, want 1: $out"
entry sfy failed
[ "$("$sfy_bin" --version)" = 0.40.0 ] || fail "the old sfy is not back"
entry lagom-factory updated
entry restart updated

# A failed installer of lagom-factory does not stop the next parts.
machine
echo "exit 1" >"$tmp/origin/install.sh"
git -C "$tmp/origin" commit -qam broken
update
[ "$rc" = 1 ] || fail "a failed installer exited $rc, want 1: $out"
entry lagom-factory failed
entry layer current
entry restart updated

# A clone with local changes or on another branch is left as it is.
for change in file branch; do
	machine
	new_commit
	case $change in
	file) echo mine >"$lagom/mine" ;;
	branch) git -C "$lagom" checkout -q -b mine ;;
	esac
	update
	entry lagom-factory skipped
	[ "$(commit)" = "$first" ] || fail "$change: the changed clone moved"
done

# A first factory whose restart fails, loses its sfy process or gets no ready lead brings the
# old versions back, and the others are not touched. No run takes the same pair again, until
# one of the two changes.
for failure in not-ready no-process restart-fails; do
	machine
	old_sfy
	new_commit
	echo 0.45.2 >"$FAKE_STATE/$failure"
	update
	[ "$rc" = 1 ] || fail "$failure: a bad pair exited $rc, want 1: $out"
	[ "$("$sfy_bin" --version)" = 0.40.0 ] || fail "$failure: the old sfy is not back"
	[ "$(commit)" = "$first" ] || fail "$failure: the old commit is not back"
	[ "$(restarts one) $(restarts two)" = "2 0" ] || fail "$failure: wrong restarts: $(cat "$FAKE_LOG")"
	assert_has "$out" "the lead of one got ready only with the old versions"
	entry sfy failed
	entry lagom-factory failed
	entry restart failed
	at 27
	update
	entry sfy skipped
	entry lagom-factory skipped
	log_lacks "^curl |^lfy restart"
	new_commit
	rm "$FAKE_STATE/$failure"
	at 51
	update
	entry sfy updated
	entry lagom-factory updated
done

# The owner's commits stay, also when they came while the restart waited.
for branch in main mine; do
	machine
	new_commit
	touch "$HOME/one/.lead-down" "$HOME/two/.lead-down"
	update
	entry restart skipped
	[ "$branch" = main ] || git -C "$lagom" checkout -q -b "$branch"
	git -C "$lagom" commit -qm mine --allow-empty
	mine=$(commit)
	rm "$HOME/one/.lead-down" "$HOME/two/.lead-down"
	echo 0.45.2 >"$FAKE_STATE/not-ready"
	at 27
	update
	entry restart failed
	[ "$(commit)" = "$mine" ] || fail "the owner's commit left the branch $branch"
done

# The pair stays left alone when the first night skipped sfy.
machine
old_sfy
claude 2.1.256
new_commit
echo 0.40.0 >"$FAKE_STATE/not-ready"
update
entry restart failed
at 27
update
entry lagom-factory skipped
log_lacks "^lfy restart"

# A restart-due file can hold the old sfy version alone, without a line end. That sfy still
# comes back, and a new install keeps it in sfy.prev.
machine
old_sfy
sfy_file "$sfy_bin.prev" "echo 0.40.0"
sfy_file "$sfy_bin" "echo 0.41.0"
printf 0.40.0 >"$state/restart-due"
echo 0.45.2 >"$FAKE_STATE/not-ready"
update
[ "$("$sfy_bin" --version)" = 0.40.0 ] || fail "the sfy of restart-due is not back: $out"

# An empty one stands for a restart without a new sfy.
machine
: >"$state/restart-due"
update
[ "$rc" = 0 ] || fail "an empty restart-due exited $rc: $out"
entry restart updated

# A second update while the restart waits keeps the last sfy that a factory ran. The file of
# version 0.40.5 stands for the release of an earlier pin, which no factory ran.
machine
old_sfy
touch "$HOME/one/.lead-down" "$HOME/two/.lead-down"
update
sfy_file "$sfy_bin" "echo 0.40.5"
at 27
update
rm "$HOME/one/.lead-down" "$HOME/two/.lead-down"
echo 0.45.2 >"$FAKE_STATE/not-ready"
at 51
update
[ "$("$sfy_bin" --version)" = 0.40.0 ] || fail "a sfy that no factory ran is back: $("$sfy_bin" --version)"

# A failed install of the layer does not stop the restart part.
machine
# shellcheck disable=SC2016
printf '#!/bin/sh\n[ "$2" != install ]\n' >"$HOME/.local/bin/sfy-web"
update
[ "$rc" = 1 ] || fail "a failed install exited $rc, want 1: $out"
entry layer failed
entry restart current

# A machine without an autostart list has no factory to restart.
machine
new_layer
rm "$HOME/.config/lagom-vps/autostart"
update
[ "$rc" = 0 ] || fail "a machine without the list exited $rc: $out"
entry restart updated

[ ! -e "$tmp/sudo-called" ] || fail "a run called sudo"
printf 'daily-update: ok\n'
