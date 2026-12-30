#!/bin/sh
# Start the factory of each folder on the autostart list with "sfy up", or with "lfy up" on a
# machine that has ~/.local/bin/lfy. A folder whose lead is ready is left as it is. The boot unit
# lagom-factories.service runs this script, and so does vps/first-factory.sh. Run it as your own
# user.
#
# Usage: vps/start-factories.sh [--only DIR]
#   --only DIR  start only the factory of the folder DIR
#
# The list is ~/.config/lagom-vps/autostart, one folder per line. Each start runs in its own
# systemd scope. A failed folder does not stop the others, and the script then exits 1.
set -eu

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=../lib/common.sh
. "$here/../lib/common.sh"
use_local_bin
user_bus

only=

while [ "$#" -gt 0 ]; do
	case $1 in
	-h | --help)
		print_usage "$0"
		exit 0
		;;
	--only)
		[ "$#" -ge 2 ] || usage_error "--only needs a value"
		only=$2
		shift 2
		;;
	*) usage_error "unknown option: $1" ;;
	esac
done

list=$HOME/.config/lagom-vps/autostart
failed=0

# start_factory DIR: succeed when the lead of DIR is ready, or DIR is missing.
# The caller tests the result, which turns set -e off, so each step is checked here.
start_factory() {
	if [ ! -d "$1" ]; then
		printf 'note: %s is missing. Skipped.\n' "$1"
		return 0
	fi
	if lead_ready "$1"; then
		ok "the lead in $1 is ready"
		return 0
	fi
	name=$(basename "$1")
	# Without a terminal, sfy waits for proof that the lead started. It also keeps the command
	# from reading the list on stdin.
	(cd "$1" && systemd-run --user --scope --collect --quiet \
		--unit="lagom-up-$name-$(date +%s)" "$(factory_command)" up </dev/null) || return 1
	# "up" also exits 0 when a lead that is not ready already runs.
	lead_ready "$1" || return 1
	ok "the lead of $(factory_name "$name") started"
}

# try_factory DIR: start DIR and record a failure.
try_factory() {
	if ! start_factory "$1"; then
		printf 'failed: %s\n' "$1"
		failed=1
	fi
}

if [ -n "$only" ]; then
	try_factory "$only"
elif [ -f "$list" ]; then
	while IFS= read -r folder || [ -n "$folder" ]; do
		[ -z "$folder" ] || try_factory "$folder"
	done <"$list"
fi
exit "$failed"
