#!/bin/sh
# Keep this machine current. A run updates the lagom-vps scripts from GitHub, then sfy-web from
# your sfy-web server. A timer of systemd starts a run every 15 to 20 minutes. Run it as your
# own user.
#
# The daily parts are sfy, lagom-factory, the web layer and the restart of the factories. A run
# takes them when it is the first one between 03:00 and 05:00, or when the last try is more than
# 26 hours ago. The first run of a machine only records its time as the last try.
#
# Usage: vps/self-update.sh [--check] [--dry-run] [--now | --install]
#   --now      take the daily parts at any hour, also when ~/.config/lagom-vps/no-update exists
#   --install  write the units that run this script, and turn the timer on
#   --check    change nothing, print MISSING with a fix, exit 1 when anything is missing
#   --dry-run  print each change instead of making it
#
# A new sfy or lagom-factory that leaves the first restarted lead not ready gives way to the old
# one. No run takes that pair of versions again.
#
# The units run ~/.local/state/lagom-vps-start.sh, which chooses the scripts. It starts the
# installed ones. After 3 starts without a result, it starts the ones in lagom-vps.old.
#
# ~/.local/state/lagom-vps/update.json holds the result of the last run: running, current,
# updated, failed or skipped. It also holds the last entry of each daily part, whose result can
# be "needs a person". A new sfy-web that does not link gives way to the old one. After 3 such
# failures of one file, no run takes that file again. The result of a run that skips it for this
# reason also holds "given_up":true.
#
# A run takes the server's sfy-web when that file is at least 15 minutes old. A machine that
# is behind the server for at least 45 minutes takes a file that is at least 2 minutes old.
# ~/.local/state/lagom-vps/behind-since holds the time, in seconds since 1970, when a run
# first found another sfy-web on the server.
set -eu

here=$(cd "$(dirname "$0")" && pwd)
# The folder of the running scripts.
dir=${here%/vps}
# shellcheck source=../lib/common.sh
. "$here/../lib/common.sh"
use_local_bin
user_bus

now=
install=0
while [ "$#" -gt 0 ]; do
	if ! parse_common_flag "$1"; then
		case $1 in
		--now) now=--now ;;
		--install) install=1 ;;
		*) usage_error "unknown option: $1" ;;
		esac
	fi
	shift
done

url=https://github.com/JacobJNilsson/lagom-vps
src=$HOME/src/lagom-vps
share=$HOME/.local/share/lagom-vps
state=$HOME/.local/state/lagom-vps
starter=$state-start.sh
agent=$HOME/.config/sfy-web
bin=$HOME/.local/bin/sfy-web
units=$HOME/.config/systemd/user
timer=lagom-update.timer
unit_names="lagom-update.service lagom-update-now.service $timer"

# --- units ---------------------------------------------------------------

# starter_content: the script that the units run. It lies outside the script folders, because
# it must work also when the installed scripts do not.
starter_content() {
	cat <<'EOF'
# Written by vps/self-update.sh. The units of the updates run this file.
share=$HOME/.local/share/lagom-vps
# A power cut between the two renames of an install leaves only the .new folder.
[ -d "$share" ] || mv "$share.new" "$share"
dir=$share
# A run of self-update.sh that reaches a result writes the file ok. Without it, each start
# adds a line to the file tried.
if [ ! -e "$share/ok" ]; then
	tries=$(wc -l 2>/dev/null <"$share/tried" || echo 0)
	[ "$tries" -lt 3 ] || [ ! -d "$share.old" ] || dir=$share.old
	echo >>"$share/tried"
fi
exec sh "$dir/vps/self-update.sh" "$@"
EOF
}

# service_content FLAG: the unit of a run.
service_content() {
	cat <<EOF
[Unit]
Description=Update lagom-vps and sfy-web

[Service]
Type=oneshot
TimeoutStartSec=2h
ExecStart=/bin/sh %h/.local/state/lagom-vps-start.sh $1
EOF
}

unit_content() {
	case $1 in
	lagom-update.service) service_content "" ;;
	lagom-update-now.service) service_content --now ;;
	# The random delay keeps many machines from asking the server at the same time.
	"$timer")
		cat <<'EOF'
[Unit]
Description=Update lagom-vps and sfy-web regularly

[Timer]
OnBootSec=5min
OnUnitInactiveSec=15min
RandomizedDelaySec=5min

[Install]
WantedBy=timers.target
EOF
		;;
	esac
}

units_current() {
	starter_content | file_matches "$starter" || return 1
	for unit in $unit_names; do
		unit_content "$unit" | file_matches "$units/$unit" || return 1
	done
}

write_units() {
	starter_content | put_own "$starter" 644
	# The starter reaches the disk before a unit names it.
	run sync
	for unit in $unit_names; do
		unit_content "$unit" | put_own "$units/$unit" 644
	done
	run systemctl --user daemon-reload
}

# ensure calls the next two functions.
# shellcheck disable=SC2317
timer_on() {
	systemctl --user is-enabled "$timer" >/dev/null 2>&1 &&
		systemctl --user is-active "$timer" >/dev/null 2>&1
}

# shellcheck disable=SC2317
enable_timer() {
	run systemctl --user enable --now "$timer"
}

if [ "$install" = 1 ] || [ "$check" = 1 ]; then
	fix="run vps/self-update.sh --install"
	ensure "the units of the updates are current" units_current write_units "$fix"
	ensure "the timer $timer is on" timer_on enable_timer "$fix"
	if [ "$install" = 1 ]; then
		finish
		exit 0
	fi
fi

# --- result --------------------------------------------------------------

# The SHA-256 of the sfy-web that the result is about.
sha=
# The JSON member given_up of the next result, or empty for a result without it.
given_up=

# record RESULT TEXT: print the result, and write it to update.json unless the run only looks.
# TEXT needs no JSON escape.
record() {
	printf 'update: %s: %s\n' "$1" "$2"
	[ "$check$dry_run" = 00 ] || return 0
	top=$(printf '"time":"%s","result":"%s","sha256":"%s","text":"%s"%s' \
		"$(utc_time)" "$1" "$sha" "$2" "$given_up")
	# A later result of this run, such as of a run that stops early, does not take the member.
	given_up=
	write_result
}

utc_time() {
	date -u +%Y-%m-%dT%H:%M:%SZ
}

# write_result: write update.json from the result of sfy-web and the entries of the daily parts.
write_result() {
	{
		printf '{%s' "$top"
		for key in sfy lagom-factory layer restart; do
			[ ! -f "$state/part-$key" ] || printf ',"%s":%s' "$key" "$(cat "$state/part-$key")"
		done
		printf '}\n'
	} >"$state/update.json.new"
	mv "$state/update.json.new" "$state/update.json"
}

# 1 after the fetch step of the scripts.
fetched=0

# conclude RESULT TEXT: record the last result of the run and exit.
conclude() {
	text=$2
	if [ "$fetched" = 1 ] && [ "$dir" = "$share.old" ]; then
		text="the newest scripts do not run, so the ones before them run. $text"
	fi
	result=$1
	record "$result" "$text"
	# The file ok says that these scripts work, also when the result is failed.
	if [ "$fetched$check$dry_run" = 100 ] && [ "$dir" = "$share" ]; then
		: >"$share/ok"
	fi
	if [ "$fetched$check$dry_run" = 100 ] && daily_due; then
		update_daily
	fi
	trap - EXIT
	[ "$check" = 0 ] || finish_check
	[ "$result" != failed ] && [ "$parts_failed" = 0 ] || exit 1
	exit 0
}

# --- lagom-vps scripts ---------------------------------------------------

fetch_scripts() {
	if [ -d "$src/.git" ]; then
		# A power cut can leave a lock file of git, which stops every later fetch.
		find "$src/.git" -name '*.lock' -mmin +30 -delete
		timeout 600 git -C "$src" pull --ff-only --quiet
	else
		rm -rf "$src.new" && mkdir -p "$(dirname "$src")" &&
			timeout 600 git clone --quiet "$url" "$src.new" && mv "$src.new" "$src"
	fi
}

# scripts_parse: every script in the fetched lib and vps folders is valid shell.
scripts_parse() {
	for script in "$src"/lib/*.sh "$src"/vps/*.sh; do
		sh -n "$script" || return 1
	done
}

# update_scripts: install the lib and vps folders of the newest commit, and run the new
# self-update.sh in place of this one.
update_scripts() {
	[ -z "${LAGOM_UPDATE_RESTARTED:-}" ] || return 0
	installed=$(cat "$share/commit" 2>/dev/null) || installed=
	if [ "$check$dry_run" != 00 ]; then
		newest=$(timeout 60 git ls-remote "$url" HEAD | cut -f1)
		if [ -z "$newest" ]; then
			printf 'note: cannot reach %s\n' "$url"
		elif [ "$newest" != "$installed" ] && [ "$check" = 1 ]; then
			miss "the installed lagom-vps scripts are the newest" "run vps/self-update.sh --now"
		elif [ "$newest" != "$installed" ]; then
			printf 'would run: install commit %s of %s\n' "$newest" "$url"
		fi
		return 0
	fi
	if ! fetch_scripts; then
		printf 'note: cannot fetch %s. The run goes on with the installed scripts.\n' "$url"
		return 0
	fi
	commit=$(git -C "$src" rev-parse HEAD)
	[ "$commit" != "$installed" ] || return 0
	if ! scripts_parse; then
		printf 'note: commit %s has a script with a syntax error. The run goes on with the installed scripts.\n' "$commit"
		return 0
	fi
	rm -rf "$share.new" "$share.broken"
	mkdir -p "$share.new"
	cp -R "$src/lib" "$src/vps" "$share.new/"
	printf '%s\n' "$commit" >"$share.new/commit"
	# The files reach the disk before the renames, so a power cut leaves no empty script.
	sync
	# lagom-vps.old is always the last folder with ok. A folder without it is renamed before
	# it is removed, so a power cut leaves no half of it in place.
	if [ -e "$share/ok" ]; then
		rm -rf "$share.old"
		mv "$share" "$share.old"
	elif [ -d "$share" ]; then
		mv "$share" "$share.broken"
	fi
	mv "$share.new" "$share"
	rm -rf "$share.broken"
	printf 'changed: %s holds commit %s\n' "$share" "$commit"
	# The new script inherits the lock of this run.
	LAGOM_UPDATE_RESTARTED=1 exec sh "$share/vps/self-update.sh" $now
}

# --- sfy-web -------------------------------------------------------------

# toml_value KEY: the value of KEY in agent.toml, as vps/node-link.sh writes it.
toml_value() {
	sed -n "s/^$1 = \"\{0,1\}\([^\"]*\)\"\{0,1\}\$/\1/p" "$agent/agent.toml"
}

# server SECONDS COMMAND: run COMMAND, sfy-web-version or sfy-web-binary, on the server with
# the key and the pinned host key of the agent. With a link in agent.toml, get the same answer
# over HTTPS, and return 255 when that fails.
server() {
	if [ -n "$link" ]; then
		route=sfy-web
		[ "$2" = sfy-web-binary ] || route=sfy-web/version
		route="$route?kind=linux/$(uname -m | sed 's/aarch64/arm64/;s/x86_64/amd64/')"
		link_get "$link/api/node/$route" "$1" || return 255
		return 0
	fi
	timeout "$1" ssh -T -F none -o StrictHostKeyChecking=yes \
		-o UserKnownHostsFile="$agent/known_hosts" -o BatchMode=yes -o IdentitiesOnly=yes \
		-o IdentityFile="$agent/id_ed25519" -o ConnectTimeout=15 -p "$port" "$dest" "$2" </dev/null
}

sha_of() {
	sha256sum "$1" | cut -d' ' -f1
}

# confirm: restart the agent with the new sfy-web, and keep that file only when the link stays
# up. The file pending names it until then, so a run after a power cut confirms it.
confirm() {
	if [ -n "$link" ]; then
		set -- --link "$link"
	else
		set -- --server-host "${dest#*@}" --server-port "$port"
	fi
	if sh "$here/node-link.sh" --start "$@"; then
		rm -f "$state/pending" "$state/behind-since"
		conclude updated "sfy-web is new and its link is up"
	fi
	cp -p "$bin.prev" "$bin.new"
	mv "$bin.new" "$bin"
	printf '%s\n' "$sha" >>"$state/failures"
	rm -f "$state/pending"
	systemctl --user restart sfy-web-agent.service
	conclude failed "the link did not come up, so the old sfy-web is back"
}

# behind_since: the time in behind-since, or the time of this call when the file does not
# hold a past time.
behind_since() {
	time=$(date +%s)
	since=$(cat "$state/behind-since" 2>/dev/null) || since=
	# The shell reads a number with a leading 0 as octal, and stops the run at 08.
	case $since in
	'' | 0* | *[!0-9]*) since=$time ;;
	esac
	# A time in the future means that the clock jumped back.
	[ "$since" -le "$time" ] || since=$time
	printf '%s\n' "$since"
}

update_sfy_web() {
	[ -f "$agent/agent.toml" ] || conclude skipped "this machine has no link to a sfy-web server"
	link=$(toml_value link)
	dest=$(toml_value host)
	port=$(toml_value port)
	port=${port:-22}
	sha=$(sha_of "$bin")
	if [ "$check$dry_run" = 00 ] && [ -f "$state/pending" ]; then
		[ "$(cat "$state/pending")" != "$sha" ] || confirm
		# A power cut came before the new file took the place of the old one.
		rm -f "$state/pending"
	fi

	rc=0
	# A server without this command starts the bridge, which ends with its input or here.
	answer=$(server 30 sfy-web-version) || rc=$?
	[ "$rc" != 255 ] || conclude skipped "the server does not answer"
	if [ "$(printf '%s\n' "$answer" | wc -l)" != 1 ] ||
		! printf '%s\n' "$answer" | grep -qxE '[0-9a-f]{64} [a-z0-9]+/[a-z0-9_]+ [0-9]+ [0-9]+'; then
		conclude skipped "this server offers no update"
	fi
	read -r offered kind size age <<EOF
$answer
EOF
	if [ "$offered" = "$sha" ]; then
		[ "$check$dry_run" != 00 ] || rm -f "$state/behind-since"
		conclude current "sfy-web is the same as the server's"
	fi
	since=$(behind_since)
	[ "$check$dry_run" != 00 ] || printf '%s\n' "$since" >"$state/behind-since"
	case $(uname -m) in
	aarch64) own=linux/arm64 ;;
	x86_64) own=linux/amd64 ;;
	*) own=unknown ;;
	esac
	[ "$kind" = "$own" ] || conclude skipped "the sfy-web of the server is for $kind, this machine is $own"
	failures=$(grep -cxF "$offered" "$state/failures" 2>/dev/null) || true
	if [ "${failures:-0}" -ge 3 ]; then
		sha=$offered
		given_up=',"given_up":true'
		conclude skipped "this sfy-web failed 3 times, so no run takes it again"
	fi
	# A file that changed less than 15 minutes ago can still change. A server that gets new
	# files often can hold a machine back for hours, so after 45 minutes 2 minutes are enough.
	min_age=900
	[ $(($(date +%s) - since)) -lt 2700 ] || min_age=120
	[ "$age" -ge "$min_age" ] || conclude current "a new version comes in a few minutes"
	if [ "$check" = 1 ]; then
		miss "sfy-web is the same as the server's" "run vps/self-update.sh --now"
		conclude skipped "a check leaves sfy-web as it is"
	fi
	[ "$dry_run" = 0 ] || conclude skipped "a dry run leaves sfy-web as it is"

	sha=$offered
	problem=
	if ! server 600 sfy-web-binary >"$bin.new"; then
		problem="the fetch failed"
	elif [ "$(wc -c <"$bin.new")" -ne "$size" ]; then
		problem="the new file has the wrong size"
	elif [ "$(sha_of "$bin.new")" != "$offered" ]; then
		problem="the new file has the wrong SHA-256"
	elif ! { chmod 755 "$bin.new" && timeout 60 "$bin.new" layer path >/dev/null; }; then
		problem="the new file does not run"
	fi
	if [ -n "$problem" ]; then
		rm -f "$bin.new"
		conclude failed "$problem"
	fi
	cp -p "$bin" "$bin.prev"
	printf '%s\n' "$offered" >"$state/pending"
	sync
	mv "$bin.new" "$bin"
	confirm
}

# --- daily parts ---------------------------------------------------------

# 1 after a daily part failed.
parts_failed=0

# plain: drop the characters of stdin that a JSON string must escape.
plain() {
	# shellcheck disable=SC1003
	tr -d '"\\'
}

# daily_due: this run takes the daily parts.
daily_due() {
	[ -z "$now" ] || return 0
	# The first run only records the time, so a new machine takes the parts at night.
	if [ ! -f "$state/daily" ]; then
		date +%s >"$state/daily"
		return 1
	fi
	age=$(($(date +%s) - $(cat "$state/daily")))
	# 26 hours, for a machine that is off at night.
	[ "$age" -le 93600 ] || return 0
	case $(date +%H) in
	# The window is 2 hours long, so a younger try is from this window.
	03 | 04) [ "$age" -ge 7200 ] ;;
	*) return 1 ;;
	esac
}

# part NAME RESULT VERSION TEXT: record the entry of one daily part. TEXT needs no JSON escape.
part() {
	printf 'update: %s: %s: %s\n' "$1" "$2" "$4"
	printf '{"time":"%s","result":"%s","version":"%s","text":"%s"}' \
		"$(utc_time)" "$2" "$3" "$4" >"$state/part-$1"
	[ "$2" != failed ] || parts_failed=1
	write_result
}

sfy_bin=$HOME/.local/bin/sfy
lagom_dir=$HOME/src/lagom-factory

# installed_sfy: the version of sfy, or nothing when it does not run.
installed_sfy() {
	"$sfy_bin" --version 2>/dev/null | head -n 1 | plain
}

put_back_sfy() {
	[ ! -x "$sfy_bin.prev" ] || { cp -p "$sfy_bin.prev" "$sfy_bin.new" && mv "$sfy_bin.new" "$sfy_bin"; }
}

lagom_commit() {
	git -C "$lagom_dir" rev-parse HEAD 2>/dev/null || echo -
}

# lagom_default: the remote branch that the clone follows.
lagom_default() {
	git -C "$lagom_dir" symbolic-ref --quiet --short refs/remotes/origin/HEAD || echo origin/main
}

# lagom_left: why a run leaves the clone as it is, or nothing when it can update it.
lagom_left() {
	if [ ! -d "$lagom_dir/.git" ]; then
		echo "lagom-factory is not cloned"
	elif [ -n "$(git -C "$lagom_dir" status --porcelain)" ]; then
		echo "the clone has local changes"
	elif [ "origin/$(git -C "$lagom_dir" symbolic-ref --quiet --short HEAD)" != "$(lagom_default)" ]; then
		echo "the clone is not on its default branch"
	fi
}

# target_pair LEFT: the sfy version and the lagom-factory commit that an update would leave.
target_pair() {
	pin=$(sed -n 's/^sfy_version=//p' "$here/factory-tools.sh" | head -n 1)
	version=$(printf '%s\n%s\n' "$pin" "$(installed_sfy)" | sort -V | tail -n 1)
	commit=$(lagom_commit)
	if [ -z "$1" ]; then
		# Without the network, the pair holds the commit of the last fetch.
		GIT_TERMINAL_PROMPT=0 timeout 600 git -C "$lagom_dir" fetch --quiet || :
		commit=$(git -C "$lagom_dir" rev-parse "$(lagom_default)")
	fi
	printf '%s %s\n' "$version" "$commit"
}

# read_due: set due_sfy and due_commit from the file restart-due, which holds the versions to
# put back. Each is "-" for a part with nothing to put back. The file can also hold the sfy
# alone without a line end, or nothing.
read_due() {
	due_sfy='' due_commit=''
	[ ! -f "$state/restart-due" ] || read -r due_sfy due_commit <"$state/restart-due" || :
	due_sfy=${due_sfy:--} due_commit=${due_commit:--}
}

# mark_due OLD_SFY OLD_COMMIT: the factories need a restart. An argument is "-" for a part that
# did not change. A run that stops early leaves the file to the next one.
mark_due() {
	# The file restart-done lists the factories that already restarted with the earlier
	# versions. Those versions work, so they are not what to put back.
	[ ! -s "$state/restart-done" ] || rm -f "$state/restart-due" "$state/restart-done"
	read_due
	[ "$due_sfy" != - ] || due_sfy=$1
	[ "$due_commit" != - ] || due_commit=$2
	printf '%s %s\n' "$due_sfy" "$due_commit" >"$state/restart-due"
}

update_sfy() {
	old=$(installed_sfy)
	old_sha=$(sha_of "$sfy_bin" 2>/dev/null)
	rc=0
	out=$(timeout 900 sh "$here/factory-tools.sh" --only sfy 2>&1) || rc=$?
	printf '%s\n' "$out"
	line=$(printf '%s\n' "$out" | tail -n 1 | plain)
	if [ "$(sha_of "$sfy_bin" 2>/dev/null)" = "$old_sha" ]; then
		case $rc in
		0) part sfy current "$old" "sfy stays" ;;
		3) part sfy "needs a person" "$old" "$line" ;;
		4) part sfy skipped "$old" "$line" ;;
		*) part sfy failed "$old" "the update of sfy failed, see the journal" ;;
		esac
	elif [ -n "$(installed_sfy)" ]; then
		mark_due "${old:--}" -
		part sfy updated "$(installed_sfy)" "sfy is new"
	else
		put_back_sfy
		part sfy failed "$old" "the new sfy does not run, so the old one is back"
	fi
}

# update_lagom LEFT: update the clone of lagom-factory. LEFT is the output of lagom_left, and a
# clone with such a reason stays as it is.
update_lagom() {
	before=$(lagom_commit)
	if [ -n "$1" ]; then
		part lagom-factory skipped "$before" "$1"
		return
	fi
	rc=0
	GIT_TERMINAL_PROMPT=0 timeout 900 sh "$here/agent-tools.sh" --no-check || rc=$?
	after=$(lagom_commit)
	[ "$after" = "$before" ] || mark_due - "$before"
	if [ "$rc" != 0 ]; then
		part lagom-factory failed "$after" "the update of lagom-factory failed, see the journal"
	elif [ "$after" != "$before" ]; then
		part lagom-factory updated "$after" "lagom-factory is new"
	else
		part lagom-factory current "$after" "lagom-factory is the newest"
	fi
}

# layer_sum: a short sum of the installed web layer files.
layer_sum() {
	folder=$(sfy-web layer path 2>/dev/null) && [ -d "$folder" ] || return 0
	(cd "$folder" && find . -type f -exec sha256sum {} + | sort) | sha256sum | cut -c1-12
}

update_layer() {
	if ! sfy-web layer path >/dev/null 2>&1; then
		part layer skipped "" "there is no sfy-web with a web layer"
		return
	fi
	before=$(layer_sum)
	rc=0
	timeout 600 sfy-web layer install || rc=$?
	after=$(layer_sum)
	[ "$after" = "$before" ] || mark_due - -
	if [ "$rc" != 0 ]; then
		part layer failed "$after" "sfy-web layer install failed, see the journal"
	elif [ "$after" != "$before" ]; then
		part layer updated "$after" "the web layer is new"
	else
		part layer current "$after" "the web layer is the newest"
	fi
}

# factory_runs DIR: the sfy process of the factory in DIR runs.
factory_runs() {
	factory=$(cd "$1" 2>/dev/null && "$(factory_command)" factory-folder --check </dev/null 9>&-) || return 1
	pid=$(cat "$factory/sfy.pid" 2>/dev/null) || return 1
	[ "$(ps -o comm= -p "$pid")" = sfy ]
}

# restart_factory DIR: restart the sfy process, and wait at most 5 minutes until it runs and
# the lead is ready. The lead lives on across a restart, so it can be ready without sfy. The
# new process lives on in its own scope, so it must not hold the lock of this run. It also
# must not inherit the mark that makes a later run skip the lock.
restart_factory() {
	(cd "$1" && unset LAGOM_UPDATE_RESTARTED && systemd-run --user --scope --collect --quiet \
		--unit="lagom-restart-$(basename "$1")-$(date +%s)" "$(factory_command)" restart </dev/null 9>&-) || return 1
	tries=0
	until factory_runs "$1" && lead_ready "$1" </dev/null 9>&-; do
		tries=$((tries + 1))
		[ "$tries" -lt 60 ] || return 1
		sleep 5
	done
}

# roll_back DIR OLD_SFY OLD_COMMIT: put the old versions back after the factory in DIR did not
# get ready, and restart it with them.
roll_back() {
	name=$(basename "$1" | plain)
	if [ "$2$3" = -- ]; then
		part restart failed "" "the lead of $name did not get ready, so no other factory restarted"
		return
	fi
	printf '%s\n' "$pair" >"$state/bad-pair"
	if [ "$2" != - ]; then
		put_back_sfy
		part sfy failed "$(installed_sfy)" "no lead got ready with the new versions, so the old sfy is back"
	fi
	if [ "$3" != - ]; then
		# The restart can wait for nights, so the owner can have changed the clone since its update.
		reason=$(lagom_left)
		[ -n "$reason" ] || git -C "$lagom_dir" merge-base --is-ancestor HEAD "$(lagom_default)" ||
			reason="the clone has commits of its own"
		if [ -n "$reason" ]; then
			part lagom-factory failed "$(lagom_commit)" "no lead got ready with the new versions, and $reason, so it stays"
		elif git -C "$lagom_dir" reset --quiet --keep "$3"; then
			part lagom-factory failed "$3" "no lead got ready with the new versions, so the old commit is back"
		else
			part lagom-factory failed "$(lagom_commit)" "the old commit cannot come back, see the journal"
		fi
	fi
	if restart_factory "$1"; then
		part restart failed "" "the lead of $name got ready only with the old versions, so no other factory restarted"
	else
		part restart failed "" "the lead of $name does not get ready, also with the old versions"
	fi
}

restart_factories() {
	if [ ! -f "$state/restart-due" ]; then
		part restart current "" "nothing changed, so no factory restarted"
		return
	fi
	read_due
	# The file restart-done lists the factories that restarted for this change. After one of
	# them, a failed restart puts nothing back and does not stop the others.
	proven=0
	[ ! -s "$state/restart-done" ] || proven=1
	count=0
	bad=
	waiting=
	rolled_back=0
	list=$HOME/.config/lagom-vps/autostart
	[ -f "$list" ] || list=/dev/null
	while IFS= read -r folder || [ -n "$folder" ]; do
		if [ -z "$folder" ] || ! factory_runs "$folder"; then
			continue
		fi
		if grep -qxF "$folder" "$state/restart-done" 2>/dev/null; then
			continue
		fi
		# A restart would also start a lead that does not run.
		if ! lead_ready "$folder" </dev/null 9>&-; then
			printf 'note: the lead in %s is not ready, so its factory does not restart\n' "$folder"
			waiting="$waiting $(basename "$folder" | plain)"
			continue
		fi
		count=$((count + 1))
		if ! restart_factory "$folder"; then
			if [ "$proven" = 0 ] && [ "$count" = 1 ]; then
				roll_back "$folder" "$due_sfy" "$due_commit"
				rolled_back=1
				break
			fi
			bad="$bad $(basename "$folder" | plain)"
		fi
		printf '%s\n' "$folder" >>"$state/restart-done"
	done <"$list"
	if [ "$rolled_back" = 1 ] || [ -z "$waiting" ]; then
		rm -f "$state/restart-due" "$state/restart-done"
	fi
	[ "$rolled_back" = 0 ] || return 0
	outcome=updated
	[ "$count" != 0 ] || [ -z "$waiting" ] || outcome=skipped
	[ -z "$waiting" ] || waiting=", and the restart waits for:$waiting"
	if [ -n "$bad" ]; then
		part restart failed "" "no ready lead after the restart of:$bad$waiting"
	else
		part restart "$outcome" "" "restarted $count running factories$waiting"
	fi
}

update_daily() {
	date +%s >"$state/daily"
	left=$(lagom_left)
	pair=$(target_pair "$left")
	if [ "$pair" = "$(cat "$state/bad-pair" 2>/dev/null)" ]; then
		text="no lead got ready with this pair of sfy and lagom-factory, so no run takes it"
		part sfy skipped "$(installed_sfy)" "$text"
		part lagom-factory skipped "$(lagom_commit)" "$text"
	else
		update_sfy
		update_lagom "$left"
	fi
	update_layer
	restart_factories
}

# --- run -----------------------------------------------------------------

if [ "$check$dry_run" = 00 ]; then
	mkdir -p "$state"
	if [ -z "${LAGOM_UPDATE_RESTARTED:-}" ]; then
		exec 9>"$state/lock"
		if ! flock -n 9; then
			printf 'note: another run is active\n'
			exit 0
		fi
	fi
fi
if [ "$check$dry_run" = 00 ] && [ -z "$now" ] && [ -e "$HOME/.config/lagom-vps/no-update" ]; then
	conclude skipped "automatic updates are off, because ~/.config/lagom-vps/no-update exists"
fi
[ "$check$dry_run" != 00 ] || record running "the update runs"
trap 'record failed "the run stopped early, see the journal"' EXIT
trap 'exit 1' HUP INT TERM
update_scripts
fetched=1
# --check reports the units above.
[ "$check" = 1 ] || units_current || write_units
update_sfy_web
