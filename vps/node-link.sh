#!/bin/sh
# Write the files that link this machine to sfy-web: the agent's key, the pinned host key of
# the server, agent.toml, sfy's deny_read list and the unit of the agent. It does not enable
# or start the unit. Run it as your own user.
#
# Usage: vps/node-link.sh [--check] [--dry-run] --server-host HOST --server-user USER
#                         [--server-port N] --host-key "ssh-ed25519 KEY"
#   --server-host HOST  name or address of the server, as the agent dials it
#   --server-user USER  user that runs sfy-web on the server
#   --server-port N     SSH port of the server (default: 22)
#   --host-key KEY      the server's host key: "ssh-ed25519" and the base64 key
#   --check             change nothing, print MISSING with a fix, exit 1 when anything is missing
#   --dry-run           print each change instead of making it
#
# The script never overwrites a key and does not touch ~/.ssh. A second run changes nothing.
set -eu

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=../lib/common.sh
. "$here/../lib/common.sh"

host=
user=
port=22
host_key=

while [ "$#" -gt 0 ]; do
	if parse_common_flag "$1"; then
		shift
		continue
	fi
	case $1 in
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
case $user in
'' | -* | *[!A-Za-z0-9._-]*) usage_error "--server-user must be a user name" ;;
esac
case $port in
'' | 0* | *[!0-9]* | ??????*) usage_error "--server-port must be a port number" ;;
esac
[ "$port" -le 65535 ] || usage_error "--server-port must be a port number"
case ${host_key#ssh-ed25519 } in
"$host_key" | '' | *[!A-Za-z0-9+/=]*) usage_error "--host-key must be \"ssh-ed25519 KEY\"" ;;
esac

dir=$HOME/.config/sfy-web
key=$dir/id_ed25519
known_hosts=$dir/known_hosts
agent_toml=$dir/agent.toml
sfy_config=$HOME/.sfy/config.toml
unit=sfy-web-agent.service
unit_file=$HOME/.config/systemd/user/$unit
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

deny_label="deny_read in $sfy_config covers the agent's folder"
deny_fix=$fix
[ -z "$(deny_list)" ] || deny_fix="add \"~/.config/sfy-web\" to the deny_read list in $sfy_config"

ensure "the agent has a key in a private folder" key_ok key_apply "$fix"
ensure "$known_hosts pins the server's host key" known_hosts_ok known_hosts_apply "$fix"
ensure "$agent_toml names the server" agent_toml_ok agent_toml_apply "$fix"
ensure "$deny_label" deny_read_ok deny_read_apply "$deny_fix"
ensure "the unit $unit is current" unit_ok unit_apply "$fix"
finish
