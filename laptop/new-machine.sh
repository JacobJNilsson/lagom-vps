#!/bin/sh
# Prepare a new VPS from your own computer. It works over SSH: it checks both logins, copies
# the lagom-vps scripts to the VPS, sets up the host, installs the tools and logs the VPS in.
#
# Usage: laptop/new-machine.sh [--check] [--dry-run] --vps LOGIN --server LOGIN --name NAME
#                              --factory DIR [--label TEXT] [--github] [--no-login]
#   --vps LOGIN      SSH login of the new VPS, for example ubuntu@203.0.113.7
#   --server LOGIN   SSH login of your sfy-web server
#   --name NAME      machine name: 1 to 16 of a-z, 0-9 and -
#   --factory DIR    folder name of the first factory: a-z, 0-9 and -
#   --label TEXT     display name of the machine's owner (default: the machine name)
#   --github         also log the VPS in to GitHub
#   --no-login       open no login. Exit 3 with the command that the account's owner runs.
#   --check          check the VPS, change nothing on it, exit 1 when anything is missing
#   --dry-run        print what the VPS scripts would change, and open no login
#
# A login is an address or a name from your SSH config. The account logins run in this
# terminal, and the script keeps none of their output. --factory is checked before the first
# SSH call, and no step reads it. Exit codes: 0 done, 1 error, 2 usage error, 3 waiting for a
# login. A second run changes only what is missing.
set -eu

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=../lib/common.sh
. "$here/../lib/common.sh"

vps=
server=
name=
factory=
label=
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
	--vps | --server | --name | --factory | --label)
		[ "$#" -ge 2 ] || usage_error "$1 needs a value"
		case $1 in
		--vps) vps=$2 ;;
		--server) server=$2 ;;
		--name) name=$2 ;;
		--factory) factory=$2 ;;
		--label) label=$2 ;;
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
	printf '== %s of 5: %s\n' "$1" "$2"
}

# run_vps RUNNER SCRIPT ARG...: run a script of vps/ on the VPS with RUNNER, "sh" or "sudo sh".
# Under --check a failure counts as missing and the run goes on. Else it stops the command.
run_vps() {
	rv_cmd="$1 \"$vps_dir/vps/$2\""
	shift 2
	for rv_arg in "$@" $mode; do
		rv_cmd="$rv_cmd $(sh_quote "$rv_arg")"
	done
	if ! vps_ssh "$rv_cmd"; then
		[ "$check" = 1 ] || exit 1
		missing=1
	fi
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
			tar --warning=no-unknown-keyword -xf - -C \"\$d.new\" && rm -rf \"\$d\" && mv \"\$d.new\" \"\$d\""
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

stage_logins
stage_copy
stage_host
stage_tools
stage_vps_logins
finish
