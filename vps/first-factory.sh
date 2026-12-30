#!/bin/sh
# Make the folder ~/DIR, trust it, start its factory and start it again at each boot.
# Run it as your own user.
#
# Usage: vps/first-factory.sh [--check] [--dry-run] --factory DIR
#   --factory DIR  name of the factory's folder in the home folder: a-z, 0-9 and "-"
#   --check        change nothing, print MISSING with a fix, exit 1 when anything is missing
#   --dry-run      print each change instead of making it
#
# The folder goes on the list ~/.config/lagom-vps/autostart. At boot, lagom-factories.service
# runs ~/.local/share/lagom-vps/vps/start-factories.sh for the folders on that list.
# Exit code 3: the lead needs an answer in its terminal. A second run changes nothing.
set -eu

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=../lib/common.sh
. "$here/../lib/common.sh"
use_local_bin
user_bus

dir=

while [ "$#" -gt 0 ]; do
	if parse_common_flag "$1"; then
		shift
		continue
	fi
	case $1 in
	--factory)
		[ "$#" -ge 2 ] || usage_error "--factory needs a value"
		dir=$2
		shift 2
		;;
	*) usage_error "unknown option: $1" ;;
	esac
done

case $dir in
'' | -* | *[!a-z0-9-]*) usage_error "--factory must be a folder name of a-z, 0-9 and \"-\"" ;;
esac

folder=$HOME/$dir
shown='~'/$dir
list=$HOME/.config/lagom-vps/autostart
unit=lagom-factories.service
unit_file=$HOME/.config/systemd/user/$unit

folder_ok() {
	[ -d "$folder" ]
}

folder_apply() {
	run mkdir -p "$folder"
}

list_ok() {
	grep -qsxF "$folder" "$list"
}

list_apply() {
	# awk ends the last line, so the new folder gets a line of its own.
	{
		[ ! -f "$list" ] || awk 1 "$list"
		printf '%s\n' "$folder"
	} | put_own "$list" 600
}

unit_content() {
	cat <<'EOF'
[Unit]
Description=Start the lagom factories of the autostart list

[Service]
Type=oneshot
RemainAfterExit=yes
Environment=PATH=%h/.local/bin:/usr/local/bin:/usr/bin:/bin
ExecStart=%h/.local/share/lagom-vps/vps/start-factories.sh

[Install]
WantedBy=default.target
EOF
}

unit_ok() {
	unit_content | file_matches "$unit_file"
}

unit_apply() {
	unit_content | put_own "$unit_file" 644
	run systemctl --user daemon-reload
}

enabled_ok() {
	systemctl --user is-enabled --quiet "$unit" 2>/dev/null
}

enabled_apply() {
	run systemctl --user enable "$unit"
}

fix="vps/first-factory.sh --factory $dir"
command=$(factory_command)
name=$(factory_name "$dir")
ensure "the folder ~/$dir exists" folder_ok folder_apply "$fix"
if [ "$check" = 0 ]; then
	run lagom-trust add "$folder"
	[ "$dry_run" = 1 ] || ok "$shown is trusted"
fi
ensure "$shown is on the autostart list" list_ok list_apply "$fix"
ensure "the unit $unit is current" unit_ok unit_apply "$fix"
ensure "$unit starts the factories at boot" enabled_ok enabled_apply "$fix"

if [ "$check" = 1 ]; then
	if ! have "$command" || ! have lagom-trust; then
		miss "$command and lagom-trust are on the PATH" "run laptop/new-machine.sh"
	elif lead_ready "$folder"; then
		ok "the lead of $name is ready"
	else
		miss "the lead of $name is ready" "$fix"
	fi
elif ! run sh "$here/start-factories.sh" --only "$folder"; then
	printf 'PERSON: The lead of %s needs an answer in its terminal.\n' "$name"
	printf '        Answer the dialog there. To leave a tmux session and keep the lead running, press Ctrl-b d.\n'
	exit 3
fi
finish
