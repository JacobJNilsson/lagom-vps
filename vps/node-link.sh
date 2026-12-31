#!/bin/sh
# Link this machine to sfy-web, over SSH or over HTTPS. Without --start, write the agent's
# files: agent.toml, sfy's deny_read list, the unit of the agent, and its credentials. Over SSH
# those are a key and the pinned host key of the server. Over HTTPS it is the machine's link
# secret. With --start, enable the unit, start the agent and wait until its link to the server
# stays up. Run it as your own user.
#
# Usage: vps/node-link.sh [--check] [--dry-run] --server-host HOST --server-user USER
#                         [--server-port N] --host-key "ssh-ed25519 KEY"
#        vps/node-link.sh --start [--dry-run] --server-host HOST [--server-port N]
#        vps/node-link.sh [--check] [--dry-run] --link URL
#        vps/node-link.sh --start [--dry-run] --link URL
#   --link URL          https://HOST of the server. Without --start and --check, the script
#                       reads the machine's link secret from stdin.
#   --server-host HOST  name or address of the server, as the agent dials it
#   --server-user USER  user that runs sfy-web on the server
#   --server-port N     SSH port of the server (default: 22)
#   --host-key KEY      the server's host key: "ssh-ed25519" and the base64 key
#   --start             start the agent, or restart it when a file it uses changed after its
#                       start. With --link, also restart it when the server answers that this
#                       machine is not online. Wait up to 300 s for the link.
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
link=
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
	--server-host | --server-user | --server-port | --host-key | --link)
		[ "$#" -ge 2 ] || usage_error "$1 needs a value"
		case $1 in
		--server-host) host=$2 ;;
		--server-user) user=$2 ;;
		--server-port) port=$2 ;;
		--host-key) host_key=$2 ;;
		--link) link=$2 ;;
		esac
		shift 2
		;;
	*) usage_error "unknown option: $1" ;;
	esac
done

if [ -n "$link" ]; then
	https_origin "$link" || usage_error "--link must be https://HOST"
	[ -z "$host$user$host_key" ] || usage_error "--link takes no --server flag and no --host-key"
else
	case $host in
	'' | -* | *[!A-Za-z0-9.:-]*) usage_error "--server-host must be a host name or an address" ;;
	esac
	case $port in
	'' | 0* | *[!0-9]* | ??????*) usage_error "--server-port must be a port number" ;;
	esac
	[ "$port" -le 65535 ] || usage_error "--server-port must be a port number"
fi
# --start reads the files that are there, so it takes no user, host key or secret.
secret=
if [ "$do_start" = 1 ]; then
	[ "$check" = 0 ] || usage_error "--start and --check do not go together"
elif [ -n "$link" ]; then
	if [ "$check" = 0 ]; then
		IFS= read -r secret || :
		link_secret_valid "$secret" || usage_error "--link reads the link secret from stdin"
	fi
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
link_secret=$dir/link_secret
agent_toml=$dir/agent.toml
sfy_config=$HOME/.sfy/config.toml
unit=sfy-web-agent.service
unit_file=$HOME/.config/systemd/user/$unit
sfy_web=$HOME/.local/bin/sfy-web
fix="run laptop/new-machine.sh"
[ -z "$link" ] || fix="paste the line of the Machines page again"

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

# --- link secret ---------------------------------------------------------

# --check reads no secret, so it looks at the modes only.
secret_ok() {
	[ -e "$link_secret" ] && [ "$(stat -c %a "$dir" "$link_secret" | tr '\n' ' ')" = "700 600 " ] &&
		{ [ "$check" = 1 ] || printf '%s\n' "$secret" | file_matches "$link_secret"; }
}

secret_apply() {
	run mkdir -p "$dir"
	run chmod 700 "$dir"
	printf '%s\n' "$secret" | write_own "$link_secret" 600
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
	if [ -n "$link" ]; then
		printf 'link = "%s"\n' "$link"
	else
		printf 'host = "%s@%s"\n' "$user" "$host"
		[ "$port" = 22 ] || printf 'port = %s\n' "$port"
	fi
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
	for file in "$sfy_web" "$agent_toml" "$known_hosts" "$key" "$link_secret" "$unit_file"; do
		[ -e "$file" ] || continue
		[ "$started" -ge "$(stat -c %Y "$file")" ] || return 0
	done
	return 1
}

# link_state: print what the server says about the link of this machine. It fails when the
# server does not answer or refuses the secret.
link_state() {
	link_get "$link/api/node/link/state" 15 2>/dev/null
}

# server_says_offline: the server answers, and it has no session of this machine. An agent whose
# secret the server refused waits up to 1 hour before it dials again, also when the server
# accepts the secret again. A restart makes it dial at once.
server_says_offline() {
	state=$(link_state) || return 1
	! printf '%s\n' "$state" | grep -qx ONLINE=yes
}

# session_up: the server has had a session of this machine for 90 s or more. The agent must run
# that long too, because the server can still report the session of a stopped agent.
session_up() {
	[ "$(ps -o etimes= -p "$agent")" -ge 90 ] || return 1
	state=$(link_state) || return 1
	since=$(printf '%s\n' "$state" | sed -n 's/^SINCE=\([0-9]\{1,12\}\)$/\1/p')
	printf '%s\n' "$state" | grep -qx ONLINE=yes && [ -n "$since" ] &&
		[ "$since" -le $(($(date +%s) - 90)) ]
}

# link_up: with --link, session_up. Else an ssh child of the agent has an established connection
# to the server's port and is at least 90 s old. A refused link ends sooner, and an ssh that
# gets no answer never connects.
link_up() {
	agent=$(systemctl --user show -p MainPID --value "$unit")
	# A stopped unit has the pid 0.
	[ "${agent:-0}" != 0 ] || return 1
	if [ -n "$link" ]; then
		session_up
		return
	fi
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
	elif agent_stale || { [ -n "$link" ] && server_says_offline; }; then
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

if [ -n "$link" ]; then
	ensure "the link secret is in a private file" secret_ok secret_apply "$fix"
else
	ensure "the agent has a key in a private folder" key_ok key_apply "$fix"
	ensure "$known_hosts pins the server's host key" known_hosts_ok known_hosts_apply "$fix"
fi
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
