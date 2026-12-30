#!/bin/sh
# Set up a new VPS from your own computer. It works over SSH: it checks both logins, copies
# the lagom-vps scripts to the VPS, sets up the host, installs the tools, logs the VPS in,
# links it to your sfy-web server, turns automatic updates on, gives the first factory the
# sfy-web layer and starts that factory.
#
# Usage: laptop/new-machine.sh [--check] [--dry-run] --vps LOGIN --server LOGIN --name NAME
#                              --factory DIR [--label TEXT] [--github] [--no-login]
#                              [--server-address HOST]
#   --vps LOGIN      SSH login of the new VPS, for example ubuntu@203.0.113.7
#   --server LOGIN   SSH login of your sfy-web server
#   --name NAME      machine name: 1 to 16 of a-z, 0-9 and -
#   --factory DIR    folder name of the first factory: a-z, 0-9 and -
#   --label TEXT     display name of the machine's owner (default: the machine name)
#   --github         also log the VPS in to GitHub
#   --no-login       open no login and no lead. Exit 3 with the command that a person runs.
#   --server-address HOST  name or address at which the VPS reaches the server's SSH
#                    (default: what your SSH config gives for --server)
#   --check          check the VPS and the server, change nothing on them, exit 1 when
#                    anything is missing
#   --dry-run        print what the remote scripts would change, and open no login
#
# A login is an address or a name from your SSH config. The account logins run in this
# terminal, and the script keeps none of their output. When the first lead needs an answer,
# its terminal opens here too. Exit codes: 0 done, 1 error, 2 usage error, 3 waiting for a
# login or for the lead. A second run changes only what is missing.
set -eu

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=../lib/common.sh
. "$here/../lib/common.sh"

vps=
server=
name=
factory=
label=
server_host=
github=0
no_login=0

while [ "$#" -gt 0 ]; do
	if parse_common_flag "$1"; then
		shift
		continue
	fi
	case $1 in
	--github)
		github=1
		shift
		;;
	--no-login)
		no_login=1
		shift
		;;
	--vps | --server | --name | --factory | --label | --server-address)
		[ "$#" -ge 2 ] || usage_error "$1 needs a value"
		case $1 in
		--vps) vps=$2 ;;
		--server) server=$2 ;;
		--name) name=$2 ;;
		--factory) factory=$2 ;;
		--label) label=$2 ;;
		--server-address) server_host=$2 ;;
		esac
		shift 2
		;;
	*) usage_error "unknown option: $1" ;;
	esac
done

# A login that starts with - would reach ssh as an option.
case $vps in '' | -*) usage_error "--vps needs a login" ;; esac
case $server in '' | -*) usage_error "--server needs a login" ;; esac
case $name in '' | *[!a-z0-9-]*) usage_error "--name takes 1 to 16 of a-z, 0-9 and -" ;; esac
[ "${#name}" -le 16 ] || usage_error "--name takes 1 to 16 of a-z, 0-9 and -"
case $factory in '' | -* | *[!a-z0-9-]*) usage_error "--factory takes a folder name of a-z, 0-9 and -" ;; esac

mode=
if [ "$check" = 1 ]; then
	mode=--check
elif [ "$dry_run" = 1 ]; then
	mode=--dry-run
fi

# sh_quote ARG: ARG in single quotes, for a remote command line.
sh_quote() {
	printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"
}

# The control socket lives under /tmp, because macOS limits a socket path to 104 bytes.
ctl=$(mktemp -d "$root_prefix/tmp/lagom-vps.XXXXXX")
stage_dir=

# vps_mux ARG...: ssh over the one shared connection to the VPS.
vps_mux() {
	ssh -o BatchMode=yes -o ControlMaster=auto -o ControlPath="$ctl/vps" -o ControlPersist=300 "$@"
}

# vps_ssh COMMAND...: run COMMAND on the VPS.
vps_ssh() {
	vps_mux "$vps" "$@"
}

# vps_tty COMMAND...: like vps_ssh, with this terminal connected to COMMAND, for a login.
vps_tty() {
	vps_mux -t "$vps" "$@"
}

# A command over SSH has no ~/.local/bin on its PATH. The remote shell expands the variables.
# shellcheck disable=SC2016
on_path='PATH="$HOME/.local/bin:$PATH"'

server_ssh() {
	ssh -o BatchMode=yes "$server" "$@"
}

cleanup() {
	if [ -n "$stage_dir" ]; then
		vps_ssh "rm -rf $(sh_quote "$stage_dir")" || printf 'note: %s is left on the VPS\n' "$stage_dir"
	fi
	ssh -o BatchMode=yes -o ControlPath="$ctl/vps" -O exit "$vps" >/dev/null 2>&1 || true
	rm -rf "$ctl"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

step() {
	printf '== %s of 9: %s\n' "$1" "$2"
}

# remote_args ARG...: the arguments and the mode flag, quoted for a remote command line.
remote_args() {
	for ra_arg in "$@" $mode; do
		printf ' %s' "$(sh_quote "$ra_arg")"
	done
}

# Under --check a failed remote check counts as missing and the run goes on. Else a failed
# remote script stops the command.
remote_failed() {
	[ "$check" = 1 ] || exit 1
	missing=1
}

# vps_script RUNNER SCRIPT ARG...: run a script of vps/ on the VPS with RUNNER, "sh" or
# "sudo sh", and return its exit code.
vps_script() {
	vs_cmd="$1 \"$vps_dir/vps/$2\""
	shift 2
	vps_ssh "$vs_cmd$(remote_args "$@")"
}

run_vps() {
	vps_script "$@" || remote_failed
}

# run_server SCRIPT ARG...: run a script of server/ on the server, from a temporary folder.
run_server() {
	rs_script=$1
	shift
	# The remote shell expands $d.
	# shellcheck disable=SC2016
	rs_cmd='d=$(mktemp -d) && trap '\''rm -rf "$d"'\'' EXIT &&
		tar --warning=no-unknown-keyword -xf - -C "$d" && sh "$d/server/'$rs_script'"'
	COPYFILE_DISABLE=1 tar -C "$here/.." -cf - lib server |
		server_ssh "$rs_cmd$(remote_args "$@")" || remote_failed
}

stage_logins() {
	step 1 "Logins"
	# The first call has a connection of its own, and its debug log holds the host key that ssh
	# on this computer received. The VPS is not asked for it.
	if ! vps_arch=$(ssh -v -E "$ctl/log" -o BatchMode=yes -o ControlPath=none \
		-o StrictHostKeyChecking=accept-new "$vps" uname -m); then
		grep -v '^debug' "$ctl/log" >&2 || true
		die "this computer has no working login named $vps. Nothing was changed."
	fi
	# The last such line is the VPS, also when a jump host logs before it.
	host_key=$(sed -n 's/^debug1: Server host key: //p' "$ctl/log" | tail -n 1 | tr -d '\r')
	[ -n "$host_key" ] || die "ssh did not report the host key of $vps. Nothing was changed."
	ok "this computer logs in to the VPS ($vps_arch)"
	printf 'note: host key of the VPS: %s\n' "$host_key"
	server_arch=$(server_ssh uname -m) ||
		die "this computer has no working login named $server. Nothing was changed."
	ok "this computer logs in to the server ($server_arch)"
	[ "$vps_arch" = "$server_arch" ] ||
		die "the VPS is $vps_arch and the server is $server_arch. The VPS runs the server's sfy-web, so they must be the same."
}

# A check or a dry run gets a temporary folder, so it runs the scripts of this clone and
# writes nothing under the VPS home.
stage_copy() {
	step 2 "Copy the lagom-vps scripts to the VPS"
	if [ -n "$mode" ]; then
		stage_dir=$(vps_ssh mktemp -d)
		vps_dir=$stage_dir
		into="tar --warning=no-unknown-keyword -xf - -C $(sh_quote "$stage_dir")"
	else
		# The remote shell expands $HOME.
		# shellcheck disable=SC2016
		vps_dir='$HOME/.local/share/lagom-vps'
		into="d=\"$vps_dir\" && rm -rf \"\$d.new\" && mkdir -p \"\$d.new\" &&
			tar --warning=no-unknown-keyword -xf - -C \"\$d.new\" &&
			{ [ ! -e \"\$d/ok\" ] || { rm -rf \"\$d.old\" && mv \"\$d\" \"\$d.old\"; }; } &&
			rm -rf \"\$d\" && mv \"\$d.new\" \"\$d\""
	fi
	COPYFILE_DISABLE=1 tar -C "$here/.." -cf - lib vps | vps_ssh "$into"
}

stage_host() {
	step 3 "Host: firewall, upgrades, swap, lingering, keys-only SSH"
	run_vps sh firewall.sh
	run_vps "sudo sh" host-setup.sh
	run_vps "sudo sh" ssh-harden.sh
	[ -z "$mode" ] || return 0
	# A login without the shared connection shows that new logins still work.
	if ! ssh -o ControlPath=none -o BatchMode=yes "$vps" true; then
		# The VPS shell expands LAGOM_ROOT, the prefix that ssh-harden.sh writes under.
		# shellcheck disable=SC2016
		vps_ssh 'sudo rm -f "${LAGOM_ROOT:-}/etc/ssh/sshd_config.d/10-keys-only.conf" && sudo systemctl reload ssh' ||
			die "a new login to the VPS failed after ssh-harden.sh, and the undo failed too. On the VPS, remove /etc/ssh/sshd_config.d/10-keys-only.conf and run: sudo systemctl reload ssh"
		die "a new login to the VPS failed after ssh-harden.sh. Its settings are removed."
	fi
	ok "a new login to the VPS works after ssh-harden.sh"
}

stage_tools() {
	step 4 "Tools: packages, GitHub CLI, Claude Code, sfy, lagom-factory"
	run_vps sh factory-tools.sh
	# Step 5 runs lagom-factory's check, because it needs the git identity.
	[ "$check" = 1 ] || run_vps sh agent-tools.sh --no-check
}

# logged_in STATUS: the VPS command STATUS succeeds. Its output names the account, so drop it.
logged_in() {
	vps_ssh "$on_path $1" >/dev/null 2>&1
}

# vps_login ACCOUNT STATUS LOGIN HINT: log the VPS in to ACCOUNT unless STATUS succeeds.
# LOGIN runs in this terminal, and nothing reads its output.
vps_login() {
	if ! logged_in "$2"; then
		if [ "$no_login" = 1 ]; then
			printf 'PERSON: The owner of the %s account logs in. Run this, then run this command again:\n' "$1"
			printf '        ssh -t %s %s\n' "$vps" "$3"
			exit 3
		fi
		printf 'PERSON: The owner of the %s account logs in now.\n        %s\n' "$1" "$4"
		vps_tty "$on_path $3" || true
		logged_in "$2" || die "the VPS is not logged in to $1. Run the command again to retry."
	fi
	ok "$1 is logged in"
}

claude_login() {
	if ! vps_ssh "$on_path command -v claude" >/dev/null; then
		[ "$check" = 1 ] || die "Claude Code is not installed on the VPS."
		miss "Claude Code is not installed on the VPS" "run laptop/new-machine.sh"
	elif [ "$check" = 0 ]; then
		vps_login Claude "claude auth status" "claude auth login" \
			"Open the address below, log in, and paste the code here."
	elif logged_in "claude auth status"; then
		ok "Claude is logged in"
	else
		miss "Claude is not logged in" "ssh -t $vps claude auth login"
	fi
}

# GitHub is optional, so a missing login is a note unless --github asks for one.
github_login() {
	if [ "$github" = 1 ] && [ "$check" = 0 ]; then
		vps_login GitHub "gh auth status" \
			"gh auth login --hostname github.com --git-protocol https --web --scopes workflow" \
			"Open the address below on this computer and enter the one-time code."
		vps_ssh "gh auth setup-git" || die "gh auth setup-git failed on the VPS."
	elif logged_in "gh auth status"; then
		ok "GitHub is logged in"
	else
		printf 'note: GitHub is not logged in. Add --github to log in now, or later.\n'
	fi
}

stage_vps_logins() {
	step 5 "Logins on the VPS"
	if [ "$mode" = --dry-run ]; then
		printf 'note: a dry run opens no login and skips the check of lagom-factory\n'
	else
		claude_login
		github_login
	fi
	run_vps sh git-identity.sh --machine "$name" --name "${label:-$name}"
	[ "$mode" != --dry-run ] || return 0
	run_vps sh agent-tools.sh --check --gh-optional
	[ "$check" = 1 ] || ok "lagom-factory's check passes"
}

# The remote shell expands these paths of sfy-web.
# shellcheck disable=SC2016
server_bin='"$(readlink -f "$HOME/.local/bin/sfy-web")"'
# shellcheck disable=SC2016
vps_bin='"$HOME/.local/bin/sfy-web"'

# The VPS runs the server's own sfy-web, so both speak the same protocol.
stage_sfy_web() {
	step 6 "Copy sfy-web from the server to the VPS"
	if [ "$mode" = --dry-run ]; then
		printf 'note: a dry run copies no sfy-web\n'
		return 0
	fi
	want=$(server_ssh "sha256sum $server_bin" 2>/dev/null | cut -d' ' -f1)
	got=$(vps_ssh "sha256sum $vps_bin" 2>/dev/null | cut -d' ' -f1)
	if [ -z "$want" ]; then
		[ "$check" = 1 ] || die "the server has no sfy-web at ~/.local/bin/sfy-web."
		miss "the server has sfy-web at ~/.local/bin/sfy-web" "install sfy-web on the server"
	elif [ "$want" = "$got" ]; then
		ok "the VPS has the server's sfy-web"
	elif [ "$check" = 1 ]; then
		miss "the VPS has the server's sfy-web" "run laptop/new-machine.sh"
	else
		server_ssh "cat $server_bin" | vps_ssh "mkdir -p \"\$HOME/.local/bin\" &&
			cat >$vps_bin.new && chmod 0755 $vps_bin.new && mv $vps_bin.new $vps_bin" ||
			die "cannot copy sfy-web to the VPS."
		got=$(vps_ssh "sha256sum $vps_bin" | cut -d' ' -f1)
		[ "$want" = "$got" ] || die "sfy-web on the VPS differs from the server's. Run the command again."
		printf 'changed: ~/.local/bin/sfy-web on the VPS\n'
	fi
}

# ssh_value KEY: the value of KEY in the output of "ssh -G" for the server.
ssh_value() {
	printf '%s\n' "$ssh_config" | awk -v key="$1" '$1 == key { print $2; exit }'
}

# server_address: the host, user and port at which the VPS dials the server.
server_address() {
	ssh_config=$(ssh -G "$server") || die "ssh -G $server failed."
	host=${server_host:-$(ssh_value hostname)}
	user=$(ssh_value user)
	port=$(ssh_value port)
	case $host in
	'' | -* | *[!A-Za-z0-9.:-]*) die "the server's address is not a host name or an address: $host" ;;
	esac
}

# pin_host_key: set server_key to the server's host key as the VPS sees it. It fails, with the
# reason in why, unless the server shows the same fingerprint for its own key.
pin_host_key() {
	scan=$(vps_ssh "ssh-keyscan -t ed25519 -p $(sh_quote "$port") $(sh_quote "$host")" 2>/dev/null |
		awk '$2 == "ssh-ed25519" { print $1, $2, $3; exit }')
	if [ -z "$scan" ]; then
		why="The VPS cannot reach SSH on the server at $host:$port. Open that port for the VPS, or pass --server-address."
		return 1
	fi
	seen=$(printf '%s\n' "$scan" | vps_ssh "ssh-keygen -lf -" | awk '{ print $2 }')
	# The server's shell expands LAGOM_ROOT, the prefix of system paths.
	# shellcheck disable=SC2016
	own=$(server_ssh 'ssh-keygen -lf "${LAGOM_ROOT:-}/etc/ssh/ssh_host_ed25519_key.pub"' | awk '{ print $2 }')
	if [ -z "$seen" ] || [ "$seen" != "$own" ]; then
		why="the host key that the VPS sees at $host:$port differs from the server's own. Nothing was changed on the server."
		return 1
	fi
	server_key=${scan#* }
	ok "the host key of the server matches what the VPS sees"
}

# A check or a dry run of a VPS without a key passes this one, which no machine has.
no_key=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA

# read_agent_key: set agent_key to the key field of the agent's public key on the VPS.
read_agent_key() {
	# The VPS shell expands $HOME.
	# shellcheck disable=SC2016
	agent_key=$(vps_ssh 'cut -d" " -f2 "$HOME/.config/sfy-web/id_ed25519.pub"' 2>/dev/null) || agent_key=
	case $agent_key in *[!A-Za-z0-9+/=]*) agent_key= ;; esac
	if [ "${#agent_key}" -lt 60 ] || [ "${#agent_key}" -gt 80 ]; then
		[ -n "$mode" ] || die "the VPS has no public key of the agent in ~/.config/sfy-web/id_ed25519.pub."
		agent_key=$no_key
	fi
}

# The VPS gets the server's host key only when it matches, and the server changes only then.
stage_link() {
	step 7 "Link the VPS to sfy-web"
	server_address
	if pin_host_key; then
		run_vps sh node-link.sh --server-host "$host" --server-user "$user" \
			--server-port "$port" --host-key "$server_key"
	else
		[ "$check" = 1 ] || die "$why"
		miss "$why" "run laptop/new-machine.sh"
	fi
	read_agent_key
	run_server add-machine.sh --name "$name" --label "${label:-$name}" --key "$agent_key"
	[ "$check" = 1 ] || run_vps sh node-link.sh --start --server-host "$host" --server-port "$port"
	# From here on the VPS keeps itself current.
	run_vps sh self-update.sh --install
}

# vps_common FUNCTION [ARG]: print what a function of lib/common.sh prints on the VPS.
vps_common() {
	vps_ssh ". \"$vps_dir/lib/common.sh\" && $*"
}

lead_person() {
	printf 'PERSON: The lead of %s needs an answer in its terminal.\n' "$first_factory"
}

# lead_terminal: run the lead in a tmux session on the VPS, where sfy sets no time limit, so a
# person can answer it. A session that is there is opened again.
lead_terminal() {
	command=$(vps_common factory_command)
	first_factory=$(vps_common factory_name "$factory")
	session=$first_factory-first
	if vps_ssh "tmux has-session -t $session" 2>/dev/null; then
		open="tmux attach -t $session"
	else
		open="tmux new-session -s $session 'cd \"\$HOME/$factory\" && PATH=\"\$HOME/.local/bin:\$PATH\" exec $command'"
	fi
	if [ "$no_login" = 1 ]; then
		lead_person
		printf '        Run this, answer the dialog, press Ctrl-b d, then run this command again:\n'
		printf '        ssh -t %s %s\n' "$vps" "$(sh_quote "$open")"
		exit 3
	fi
	vps_tty "$open" || true
	if ! vps_script sh first-factory.sh --check --factory "$factory"; then
		lead_person
		printf '        Run this command again to open it.\n'
		exit 1
	fi
}

# Before the first factory starts, so its first lead starts with the layer.
stage_web_layer() {
	step 8 "Web layer: install and link the sfy-web layer"
	run_vps sh web-layer.sh --factory "$factory"
}

stage_factory() {
	step 9 "First factory"
	rc=0
	vps_script sh first-factory.sh --factory "$factory" || rc=$?
	# Exit code 3 of first-factory.sh: the lead needs a person.
	if [ "$rc" = 3 ]; then
		lead_terminal
	elif [ "$rc" != 0 ]; then
		remote_failed
	fi
}

stage_logins
stage_copy
stage_host
stage_tools
stage_vps_logins
stage_sfy_web
stage_link
stage_web_layer
stage_factory
if [ -n "$mode" ]; then
	finish
else
	first_factory=$(vps_common factory_name "$factory")
	printf 'DONE. Open sfy-web. The factory shows as %s-%s.\n' "$name" "$first_factory"
fi
