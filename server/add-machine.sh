#!/bin/sh
# Add a machine to sfy-web: its agent's key in ~/.ssh/authorized_keys and its entry in
# ~/.config/sfy-web/config.toml. Run it on the server, as the user that runs sfy-web.
#
# Usage: server/add-machine.sh [--check] [--dry-run] --name NAME --label TEXT --key BASE64
#   --name NAME    machine name: 1 to 16 of a-z, 0-9 and -
#   --label TEXT   name on the page: at most 40 characters, no control character, " or \
#   --key BASE64   the key field of the machine's ed25519 public key
#   --check        change nothing, print MISSING with a fix, exit 1 when anything is missing
#   --dry-run      print each change instead of making it
#
# The script copies each file to FILE.before-NAME-TIME before it changes it. It restarts
# sfy-web only when the service started before the last change of config.toml. When sfy-web
# then does not answer, config.toml goes back to the copy, but only when nothing but this
# machine's entry differs from it. The script never restores authorized_keys and never
# removes a key line or a machine.
set -eu

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=../lib/common.sh
. "$here/../lib/common.sh"
user_bus

name=
label=
key=

while [ "$#" -gt 0 ]; do
	if parse_common_flag "$1"; then
		shift
		continue
	fi
	case $1 in
	--name | --label | --key)
		[ "$#" -ge 2 ] || usage_error "$1 needs a value"
		case $1 in
		--name) name=$2 ;;
		--label) label=$2 ;;
		--key) key=$2 ;;
		esac
		shift 2
		;;
	*) usage_error "unknown option: $1" ;;
	esac
done

case $name in
'' | *[!a-z0-9-]*) usage_error "--name must hold a-z, 0-9 and - only" ;;
esac
[ "${#name}" -le 16 ] || usage_error "--name has at most 16 characters"
case $label in
'' | *[[:cntrl:]]* | *'"'* | *\\*) usage_error "--label must be text without control characters, \" and \\" ;;
esac
# Count characters, not bytes: drop the continuation bytes of UTF-8.
[ "$(printf '%s' "$label" | LC_ALL=C tr -d '\200-\277' | wc -c)" -le 40 ] ||
	usage_error "--label has at most 40 characters"
case $key in
*[!A-Za-z0-9+/=]*) usage_error "--key must be base64" ;;
esac
[ "${#key}" -ge 60 ] || usage_error "--key must have 60 to 80 characters"
[ "${#key}" -le 80 ] || usage_error "--key must have 60 to 80 characters"

keys=$HOME/.ssh/authorized_keys
config=$HOME/.config/sfy-web/config.toml
unit=sfy-web.service
key_line="restrict,command=\"$HOME/.local/bin/sfy-web node $name\" ssh-ed25519 $key sfy-web-agent@$name"

machine_block() {
	printf '\n[[machine]]\nname = "%s"\nlabel = "%s"\n' "$name" "$label"
}

# appended FILE CMD: print FILE, which may be missing, followed by the output of CMD.
appended() {
	if [ -f "$1" ]; then
		cat "$1"
		if [ -n "$(tail -c 1 "$1")" ]; then
			echo
		fi
	fi
	"$2"
}

# append_to FILE CMD: keep a copy of FILE, then add the output of CMD at its end.
append_to() {
	mode=600
	if [ -f "$1" ]; then
		mode=$(stat -c %a "$1")
		copy=$1.before-$name-$(date -u +%Y%m%dT%H%M%SZ)
		run cp -p "$1" "$copy"
		[ "$dry_run" = 1 ] || printf 'copy: %s\n' "$copy"
	fi
	appended "$1" "$2" | put_own "$1" "$mode"
}

print_key_line() {
	printf '%s\n' "$key_line"
}

key_ok() {
	grep -qsxF -- "$key_line" "$keys"
}

key_apply() {
	if grep -qsF -- "sfy-web node $name\"" "$keys"; then
		die "The server already has another key for $name. Remove that line by hand first."
	fi
	[ -d "${keys%/*}" ] || run mkdir -m 700 "${keys%/*}"
	append_to "$keys" print_key_line
}

# machine_ok: a [[machine]] table holds the name. Other tables do not count.
machine_ok() {
	[ -f "$config" ] && awk -v name="$name" '
		/^[[:space:]]*\[/ { inside = /^[[:space:]]*\[\[[[:space:]]*machine[[:space:]]*\]\][[:space:]]*(#.*)?$/ }
		inside && $0 ~ ("^[[:space:]]*name[[:space:]]*=[[:space:]]*[\"\047]" name "[\"\047][[:space:]]*(#.*)?$") { found = 1 }
		END { exit !found }
	' "$config"
}

machine_apply() {
	append_to "$config" machine_block
}

# state_dir: the top-level state_dir key of config.toml, else the default.
state_dir() {
	dir=$(awk '
		/^[[:space:]]*\[/ { exit }
		/^[[:space:]]*state_dir[[:space:]]*=/ && split($0, part, /["\047]/) > 2 { print part[2]; exit }
	' "$config")
	printf '%s\n' "${dir:-$HOME/.local/state/sfy-web}"
}

service_active() {
	systemctl --user is-active "$unit" >/dev/null 2>&1
}

# server_stale: sfy-web is down, or it started before the last change of config.toml.
server_stale() {
	service_active || return 0
	[ -f "$config" ] || return 1
	stamp=$(TZ=UTC systemctl --user show -p ActiveEnterTimestamp --value "$unit")
	started=$(date -d "$stamp" +%s) || return 0
	[ "$started" -lt "$(stat -c %Y "$config")" ]
}

answers() {
	socket=$(state_dir)/http.sock
	tries=30
	while [ "$tries" -gt 0 ]; do
		reply=$(curl -s --max-time 2 --unix-socket "$socket" http://localhost/healthz) || reply=
		[ "$reply" != ok ] || return 0
		sleep 2
		tries=$((tries - 1))
	done
	return 1
}

# restore_config: put the newest copy back when config.toml is that copy plus this machine.
restore_config() {
	copy=
	# The full time stamp keeps the copies of a machine named NAME-something apart.
	for file in "$config".before-"$name"-[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]T[0-9][0-9][0-9][0-9][0-9][0-9]Z; do
		[ ! -f "$file" ] || copy=$file
	done
	[ -n "$copy" ] || die "sfy-web did not start and no copy exists of $config. Check it by hand."
	if ! appended "$copy" machine_block | cmp -s - "$config"; then
		die "sfy-web did not start. config.toml changed since the copy $copy, so this script leaves it alone. Check it by hand."
	fi
	cp "$copy" "$config"
	printf 'sfy-web did not start with the new machine. config.toml is back as it was before.\n' >&2
	systemctl --user restart "$unit"
	exit 1
}

restart_and_wait() {
	systemctl --user restart "$unit" || die "cannot restart $unit"
	answers || restore_config
	ok "sfy-web answers after its restart"
}

fix="run laptop/new-machine.sh"
ensure "authorized_keys holds the key of $name" key_ok key_apply "$fix"
ensure "config.toml lists the machine $name" machine_ok machine_apply "$fix"

if [ "$check" = 1 ]; then
	if ! service_active; then
		miss "$unit is active" "$fix"
	elif server_stale; then
		miss "$unit started after the last change of config.toml" "$fix"
	else
		ok "$unit runs the current config.toml"
	fi
elif [ "$dry_run" = 1 ]; then
	# Without the write, a missing machine leaves no newer config.toml to see.
	if ! machine_ok || server_stale; then
		run systemctl --user restart "$unit"
	fi
elif server_stale; then
	restart_and_wait
fi
finish
