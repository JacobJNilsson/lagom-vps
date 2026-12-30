#!/bin/sh
# Set up this machine for sfy-web over its HTTPS link: copy the lagom-vps scripts, set up the
# host, install the tools, link the machine, turn automatic updates on, give the first factory
# the sfy-web layer and start that factory. Run it as your own user, with the machine's link
# secret on stdin.
#
# Usage: vps/here.sh --link URL --name NAME --label TEXT --factory DIR
#   --link URL     https://HOST of your sfy-web server
#   --name NAME    machine name: 1 to 16 of a-z, 0-9 and -
#   --label TEXT   display name of the machine's owner
#   --factory DIR  folder name of the first factory in the home folder: a-z, 0-9 and -
#
# Exit codes: 0 done, 1 error, 2 usage error, 3 the first lead needs an answer and there is no
# terminal. A second run changes only what is missing.
set -eu
# Read the secret first, so no later command can take it from stdin.
secret=
[ -t 0 ] || IFS= read -r secret || :

repo=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=../lib/common.sh
. "$repo/lib/common.sh"
use_local_bin
user_bus

link=
name=
label=
factory=
while [ "$#" -gt 0 ]; do
	case $1 in
	-h | --help)
		print_usage "$0"
		exit 0
		;;
	--link | --name | --label | --factory)
		[ "$#" -ge 2 ] || usage_error "$1 needs a value"
		case $1 in
		--link) link=$2 ;;
		--name) name=$2 ;;
		--label) label=$2 ;;
		--factory) factory=$2 ;;
		esac
		shift 2
		;;
	*) usage_error "unknown option: $1" ;;
	esac
done

# These values come from the server, so each is checked before a command gets it.
https_origin "$link" || usage_error "--link must be https://HOST"
case $name in '' | -* | *[!a-z0-9-]*) usage_error "--name takes 1 to 16 of a-z, 0-9 and -" ;; esac
[ "${#name}" -le 16 ] || usage_error "--name takes 1 to 16 of a-z, 0-9 and -"
case $label in '' | *[[:cntrl:]]*) usage_error "--label takes one line of text" ;; esac
case $factory in '' | -* | *[!a-z0-9-]*) usage_error "--factory takes a folder name of a-z, 0-9 and -" ;; esac
link_secret_valid "$secret" || usage_error "the link secret of the machine comes on stdin"

trap 'case $? in 0 | 3) ;; *) echo "Paste the line again. The setup goes on where it stopped." ;; esac' EXIT

# The units of the updates and of the factories run the scripts of this folder.
share=$HOME/.local/share/lagom-vps
rm -rf "$share.new"
mkdir -p "$share.new"
cp -R "$repo/lib" "$repo/vps" "$share.new/"
# The file ok marks scripts that an update run used with success. Keep those as the fallback.
if [ -e "$share/ok" ]; then
	rm -rf "$share.old"
	mv "$share" "$share.old"
fi
rm -rf "$share"
mv "$share.new" "$share"
vps=$share/vps

# firewall.sh looks for the rules of Oracle's image, which other machines lack.
if [ "$(cat "$root_prefix/sys/class/dmi/id/chassis_asset_tag" 2>/dev/null)" = OracleCloud.com ]; then
	sh "$vps/firewall.sh"
else
	printf 'note: this machine is not from Oracle, so there is no Oracle firewall to check.\n'
fi
sudo sh "$vps/host-setup.sh"
# Without a key, keys-only SSH locks everyone out.
if has_ssh_key "$HOME/.ssh/authorized_keys"; then
	sudo sh "$vps/ssh-harden.sh"
else
	printf 'note: ~/.ssh/authorized_keys holds no key, so SSH keeps its settings.\n'
fi
sh "$vps/factory-tools.sh"
sh "$vps/agent-tools.sh" --no-check
sh "$vps/git-identity.sh" --machine "$name" --name "$label"
# The agent starts after the tools, so lagom-lead is on its PATH for the page's Terminal tab.
printf '%s\n' "$secret" | sh "$vps/node-link.sh" --link "$link"
sh "$vps/node-link.sh" --start --link "$link"
sh "$vps/self-update.sh" --install
sh "$vps/web-layer.sh" --factory "$factory"

folder=$HOME/$factory
command=$(factory_command)
first_factory=$(factory_name "$factory")
full_name=$name-$first_factory

# page_reaches_lead: lagom-lead finds the pane of the lead, which the page's Terminal tab shows.
page_reaches_lead() {
	sfy_home=$(cd "$folder" && "$command" factory-folder --check) &&
		(cd "$folder" && SFY_HOME=$sfy_home lagom-lead capture --lines 1) >/dev/null 2>&1
}

# lead_terminal: run the lead in a tmux session, where a person can answer it. A session that
# is there is opened again.
lead_terminal() {
	session=$first_factory-first
	if tmux has-session -t "$session" 2>/dev/null; then
		set -- attach -t "$session"
		open_command="tmux attach -t $session"
	else
		start="cd \"\$HOME/$factory\" && PATH=\"\$HOME/.local/bin:\$PATH\" exec $command"
		set -- new-session -s "$session" "$start"
		open_command="tmux new-session -s $session '$start'"
	fi
	# tmux refuses /dev/tty as its stdin, so it gets the terminal under the device's own name.
	device=$(ps -o tty= -p $$ | tr -d ' ')
	tty=$root_prefix/dev/$device
	case $device in
	'' | '?') tty= ;;
	esac
	# /dev/tty opens only in a process that has a terminal.
	if [ -z "$tty" ] || ! (: <>"$root_prefix/dev/tty" && : <>"$tty") 2>/dev/null; then
		printf 'PERSON: The lead of %s needs an answer, and there is no terminal here.\n' "$first_factory"
		printf '        Run this, log in to Claude, then press Ctrl-b, then d:\n        %s\n' "$open_command"
		exit 3
	fi
	printf 'The lead of %s needs an answer. Log in to Claude here.\n' "$first_factory"
	printf 'To leave the lead, press Ctrl-b, then d.\n'
	tmux "$@" <"$tty" || true
	if ! sh "$vps/first-factory.sh" --check --factory "$factory"; then
		printf 'PERSON: The lead of %s still needs an answer.\n' "$first_factory"
		exit 1
	fi
}

rc=0
sh "$vps/first-factory.sh" --factory "$factory" || rc=$?
# Exit code 3 of first-factory.sh: the lead needs a person.
if [ "$rc" = 3 ]; then
	if page_reaches_lead; then
		printf 'DONE. Open the Machines page. The factory %s asks for the Claude login in its Terminal tab.\n' "$full_name"
		exit 0
	fi
	lead_terminal
elif [ "$rc" != 0 ]; then
	exit "$rc"
fi
printf 'DONE. Open the Machines page. It shows the factory %s.\n' "$full_name"
