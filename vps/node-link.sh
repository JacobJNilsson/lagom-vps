#!/bin/sh
# Link this machine to sfy-web. Without --start, write the agent's files: its key, the pinned
# host key of the server, agent.toml, sfy's deny_read list and the unit of the agent. With
# --start, enable the unit, start the agent and wait until its link to the server stays up.
# Run it as your own user.
#
# Usage: vps/node-link.sh [--check] [--dry-run] --server-host HOST --server-user USER
#                         [--server-port N] --host-key "ssh-ed25519 KEY"
#        vps/node-link.sh --start [--dry-run] --server-host HOST [--server-port N]
#   --server-host HOST  name or address of the server, as the agent dials it
#   --server-user USER  user that runs sfy-web on the server
#   --server-port N     SSH port of the server (default: 22)
#   --host-key KEY      the server's host key: "ssh-ed25519" and the base64 key
#   --start             start the agent, or restart it when a file it uses changed after its
#                       start. Wait up to 300 s for the link.
#   --check             change nothing, print MISSING with a fix, exit 1 when anything is missing
#   --dry-run           print each change instead of making it
#
# The script never overwrites a key and does not touch ~/.ssh.
set -eu

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=../lib/common.sh
. "$here/../lib/common.sh"
use_local_bin
user_bus

host=
user=
port=22
host_key=
do_start=0

while [ "$#" -gt 0 ]; do
	if parse_common_flag "$1"; then
		shift
		continue
	fi
	case $1 in
	--start)
		do_start=1
		shift
		;;
	--server-host | --server-user | --server-port | --host-key)
		[ "$#" -ge 2 ] || usage_error "$1 needs a value"
		case $1 in
		--server-host) host=$2 ;;
		--server-user) user=$2 ;;
		--server-port) port=$2 ;;
		--host-key) host_key=$2 ;;
		esac
		shift 2
		;;
	*) usage_error "unknown option: $1" ;;
	esac
done

case $host in
'' | -* | *[!A-Za-z0-9.:-]*) usage_error "--server-host must be a host name or an address" ;;
esac
case $port in
'' | 0* | *[!0-9]* | ??????*) usage_error "--server-port must be a port number" ;;
esac
[ "$port" -le 65535 ] || usage_error "--server-port must be a port number"
# --start reads the files that are there, so it takes no user and no host key.
if [ "$do_start" = 1 ]; then
	[ "$check" = 0 ] || usage_error "--start and --check do not go together"
else
	case $user in
	'' | -* | *[!A-Za-z0-9._-]*) usage_error "--server-user must be a user name" ;;
	esac
	case ${host_key#ssh-ed25519 } in
	"$host_key" | '' | *[!A-Za-z0-9+/=]*) usage_error "--host-key must be \"ssh-ed25519 KEY\"" ;;
	esac
fi

dir=$HOME/.config/sfy-web
key=$dir/id_ed25519
known_hosts=$dir/known_hosts
agent_toml=$dir/agent.toml
sfy_config=$HOME/.sfy/config.toml
unit=sfy-web-agent.service
unit_file=$HOME/.config/systemd/user/$unit
sfy_web=$HOME/.local/bin/sfy-web
fix="run laptop/new-machine.sh"

# file_is PATH MODE: PATH holds stdin and has MODE.
file_is() {
	file_matches "$1" && [ "$(stat -c %a "$1")" = "$2" ]
}

# write_own PATH MODE: put_own, and set MODE also when the content is current.
write_own() {
	put_own "$1" "$2"
	run chmod "$2" "$1"
}

# --- key -----------------------------------------------------------------

key_ok() {
	[ -e "$key" ] && [ "$(stat -c %a "$dir")" = 700 ]
}

key_apply() {
	run mkdir -p "$dir"
	run chmod 700 "$dir"
	[ -e "$key" ] || run ssh-keygen -t ed25519 -N "" -C sfy-web-agent -f "$key"
}

# --- known_hosts and agent.toml ------------------------------------------

known_hosts_content() {
	if [ "$port" = 22 ]; then
		printf '%s %s\n' "$host" "$host_key"
	else
		printf '[%s]:%s %s\n' "$host" "$port" "$host_key"
	fi
}

known_hosts_ok() {
	known_hosts_content | file_is "$known_hosts" 600
}

known_hosts_apply() {
	known_hosts_content | write_own "$known_hosts" 600
}

agent_toml_content() {
	printf 'host = "%s@%s"\n' "$user" "$host"
	[ "$port" = 22 ] || printf 'port = %s\n' "$port"
	printf 'sfy = "%s/.local/bin/sfy"\n' "$HOME"
}

agent_toml_ok() {
	agent_toml_content | file_is "$agent_toml" 600
}

agent_toml_apply() {
	agent_toml_content | write_own "$agent_toml" 600
}

# --- deny_read -----------------------------------------------------------

# A deny_read list replaces sfy's built-in one, so the line repeats the built-in paths.
deny_line='deny_read = ["~/.ssh", "~/.aws", "~/.gnupg", "~/.netrc", "~/.docker", "~/.kube", "~/.config/gh", "~/.claude.json", "~/.config/sfy-web"]'

# deny_list: print the top-level deny_read list of sfy's config, without comments.
deny_list() {
	[ -f "$sfy_config" ] || return 0
	awk '
		{ sub(/#.*/, "") }
		!inside && /^[[:space:]]*\[/ { exit }
		/^[[:space:]]*deny_read[[:space:]]*=/ { inside = 1 }
		inside { print; if (/\]/) exit }
	' "$sfy_config"
}

deny_read_ok() {
	deny_list | grep -q "[\"']~/\.config/sfy-web[\"']"
}

deny_read_apply() {
	# A list that is there belongs to its author.
	if [ -n "$(deny_list)" ]; then
		miss "$deny_label" "$deny_fix"
		exit 1
	fi
	mode=600
	[ ! -f "$sfy_config" ] || mode=$(stat -c %a "$sfy_config")
	{
		printf '%s\n' "$deny_line"
		[ ! -f "$sfy_config" ] || cat "$sfy_config"
	} | put_own "$sfy_config" "$mode"
}

# --- unit ----------------------------------------------------------------

unit_content() {
	cat <<'EOF'
[Unit]
Description=sfy-web node agent

[Service]
Environment=PATH=%h/.local/bin:/usr/local/bin:/usr/bin:/bin
ExecStart=%h/.local/bin/sfy-web agent
UMask=0077
KillMode=process
Restart=always
RestartSec=10

[Install]
WantedBy=default.target
EOF
}

unit_ok() {
	unit_content | file_is "$unit_file" 644
}

unit_apply() {
	unit_content | write_own "$unit_file" 644
}

# --- agent and link ------------------------------------------------------

# agent_stale: the agent started before the last change of a file that it runs with.
agent_stale() {
	stamp=$(TZ=UTC systemctl --user show -p ActiveEnterTimestamp --value "$unit")
	[ -n "$stamp" ] || return 0
	started=$(date -d "$stamp" +%s) || return 0
	for file in "$sfy_web" "$agent_toml" "$known_hosts" "$key" "$unit_file"; do
		[ -e "$file" ] || continue
		[ "$started" -ge "$(stat -c %Y "$file")" ] || return 0
	done
	return 1
}

# link_up: an ssh child of the agent has an established connection to the server's port and is
# at least 90 s old. A refused link ends sooner, and an ssh that gets no answer never connects.
link_up() {
	agent=$(systemctl --user show -p MainPID --value "$unit")
	# A stopped unit has the pid 0.
	[ "${agent:-0}" != 0 ] || return 1
	children=$(ps -o pid= -o etimes= -o comm= --ppid "$agent" | awk '$3 == "ssh" && $2 >= 90 { print $1 }')
	for child in $children; do
		if ss -Htnp state established dport = ":$port" | grep -qF "pid=$child,"; then
			return 0
		fi
	done
	return 1
}

start() {
	run systemctl --user daemon-reload
	run systemctl --user enable "$unit"
	if ! systemctl --user is-active "$unit" >/dev/null 2>&1; then
		run systemctl --user start "$unit"
	elif agent_stale; then
		run systemctl --user restart "$unit"
	fi
}

wait_link() {
	waited=0
	until link_up; do
		if [ "$waited" -gt 0 ] && [ $((waited % 30)) = 0 ]; then
			printf 'The link is not up yet (%s s of 300 s).\n' "$waited"
		fi
		if [ "$waited" -ge 300 ]; then
			journalctl --user -u "$unit" -n 5 --no-pager || true
			die "the link to the server did not stay up within 300 s"
		fi
		sleep 5
		waited=$((waited + 5))
	done
	ok "the link stays up"
}

if [ "$do_start" = 1 ]; then
	start
	[ "$dry_run" = 1 ] || wait_link
	finish
	exit 0
fi

# Only --check uses these two states, so ensure never applies them.
sfy_web_ok() {
	[ -x "$sfy_web" ]
}

agent_current() {
	! agent_stale
}

deny_label="deny_read in $sfy_config covers the agent's folder"
deny_fix=$fix
[ -z "$(deny_list)" ] || deny_fix="add \"~/.config/sfy-web\" to the deny_read list in $sfy_config"

ensure "the agent has a key in a private folder" key_ok key_apply "$fix"
ensure "$known_hosts pins the server's host key" known_hosts_ok known_hosts_apply "$fix"
ensure "$agent_toml names the server" agent_toml_ok agent_toml_apply "$fix"
ensure "$deny_label" deny_read_ok deny_read_apply "$deny_fix"
ensure "the unit $unit is current" unit_ok unit_apply "$fix"
if [ "$check" = 1 ]; then
	ensure "$sfy_web is installed" sfy_web_ok : "$fix"
	# Without the unit there is no agent to look at, and the line above reports that.
	if [ -e "$unit_file" ]; then
		ensure "the agent started after the last change of its files" agent_current : "$fix"
		ensure "the link to the server stays up" link_up : "$fix"
	fi
fi
finish
