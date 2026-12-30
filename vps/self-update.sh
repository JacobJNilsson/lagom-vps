#!/bin/sh
# Keep this machine current. A run updates the lagom-vps scripts from GitHub, then sfy-web from
# your sfy-web server. A timer of systemd starts a run every 15 to 20 minutes. Run it as your
# own user.
#
# Usage: vps/self-update.sh [--check] [--dry-run] [--now | --install]
#   --now      also run when ~/.config/lagom-vps/no-update exists
#   --install  write the units that run this script, and turn the timer on
#   --check    change nothing, print MISSING with a fix, exit 1 when anything is missing
#   --dry-run  print each change instead of making it
#
# The units run ~/.local/state/lagom-vps-start.sh, which chooses the scripts. It starts the
# installed ones. After 3 starts without a result, it starts the ones in lagom-vps.old.
#
# ~/.local/state/lagom-vps/update.json holds the result of the last run: running, current,
# updated, failed or skipped. A new sfy-web that does not link gives way to the old one. After
# 3 such failures of one file, no run takes that file again.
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
Nice=10
TimeoutStartSec=30min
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

# record RESULT TEXT: print the result, and write it to update.json unless the run only looks.
# TEXT needs no JSON escape.
record() {
	printf 'update: %s: %s\n' "$1" "$2"
	[ "$check$dry_run" = 00 ] || return 0
	printf '{"time":"%s","result":"%s","sha256":"%s","text":"%s"}\n' \
		"$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" "$sha" "$2" >"$state/update.json.new"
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
	record "$1" "$text"
	# The file ok says that these scripts work, also when the result is failed.
	if [ "$fetched$check$dry_run" = 100 ] && [ "$dir" = "$share" ]; then
		: >"$share/ok"
	fi
	trap - EXIT
	[ "$check" = 0 ] || finish_check
	[ "$1" != failed ] || exit 1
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
		rm -f "$state/pending"
		conclude updated "sfy-web is new and its link is up"
	fi
	cp -p "$bin.prev" "$bin.new"
	mv "$bin.new" "$bin"
	printf '%s\n' "$sha" >>"$state/failures"
	rm -f "$state/pending"
	systemctl --user restart sfy-web-agent.service
	conclude failed "the link did not come up, so the old sfy-web is back"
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
	[ "$offered" != "$sha" ] || conclude current "sfy-web is the same as the server's"
	case $(uname -m) in
	aarch64) own=linux/arm64 ;;
	x86_64) own=linux/amd64 ;;
	*) own=unknown ;;
	esac
	[ "$kind" = "$own" ] || conclude skipped "the sfy-web of the server is for $kind, this machine is $own"
	failures=$(grep -cxF "$offered" "$state/failures" 2>/dev/null) || true
	if [ "${failures:-0}" -ge 3 ]; then
		sha=$offered
		conclude skipped "this sfy-web failed 3 times, so no run takes it again"
	fi
	# A file that changed less than 15 minutes ago can still change.
	[ "$age" -ge 900 ] || conclude current "a new version comes in a few minutes"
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
