#!/bin/sh
# Install the web layer of sfy-web and link it into the factory of the folder ~/DIR. The layer
# tells the factory's lead how to answer the page and write its canvas. Run it as your own user.
#
# Usage: vps/web-layer.sh [--check] [--dry-run] --factory DIR
#   --factory DIR  name of the factory's folder in the home folder: a-z, 0-9 and "-"
#   --check        change nothing, print MISSING with a fix, exit 1 when anything is missing
#   --dry-run      print each change instead of making it
#
# sfy-web holds the files of the layer, so it installs and links them. A file of yours at the
# place of a link stops the run, and the factory stays as it is. When a lead already runs
# without the newest layer, the script prints how to give it the layer. A second run changes
# nothing.
set -eu

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=../lib/common.sh
. "$here/../lib/common.sh"
use_local_bin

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
fix="vps/web-layer.sh --factory $dir"
setup="run laptop/new-machine.sh"

folder_ok() {
	[ -d "$folder" ]
}

folder_apply() {
	if [ "$dry_run" = 1 ]; then
		run mkdir -p "$shown"
	else
		mkdir -p "$folder"
	fi
}

# conflict_hint: say how to get past what sfy-web found in the way in $factory.
conflict_hint() {
	local_dir=$factory/local
	if [ -L "$local_dir" ]; then
		printf 'sfy skips %s, because it is a link. The setup leaves it as it is.\n' "$local_dir"
	elif [ -d "$local_dir" ] && [ "$(stat -c %u "$local_dir")" != "$(id -u)" ]; then
		printf 'sfy skips %s, because another user owns it. The setup leaves it as it is.\n' "$local_dir"
	elif [ -d "$local_dir" ] && [ -n "$(find "$local_dir" -prune -perm /022)" ]; then
		printf 'sfy skips %s, because group or others can write it. Run chmod go-w %s, then run this again.\n' \
			"$local_dir" "$local_dir"
	else
		printf 'Nothing was changed in %s. Move these files out of local/, or keep the factory without the web layer.\n' \
			"$factory"
	fi
}

# layer_is_newer: a link in local/ or an installed file changed after the last start of the
# sfy process, which writes definition.toml. find reads the time of a link itself.
layer_is_newer() {
	started=$factory/definition.toml
	[ -f "$started" ] || return 1
	newer=$(
		[ ! -d "$factory/local" ] || find "$factory/local" -type l -newer "$started"
		[ ! -d "$shared" ] || find "$shared" -type f -newer "$started"
	)
	[ -n "$newer" ]
}

# The probes come first, so a run that cannot finish writes nothing.
sfy_web=sfy-web
has_layer=1
# The installed layer folder.
if ! shared=$(sfy-web layer path 2>/dev/null); then
	has_layer=0
	if [ "$check" = 1 ]; then
		miss "sfy-web on the VPS has the layer command" "$setup"
	elif [ "$dry_run" = 1 ]; then
		printf "note: sfy-web on the VPS has no layer command yet. A run copies the server's sfy-web at step 6 first.\n"
		sfy_web='~'/.local/bin/sfy-web
	else
		die "sfy-web on the VPS has no layer command. Update sfy-web on the server and run laptop/new-machine.sh again."
	fi
fi
has_lfy=1
if ! have lfy; then
	has_lfy=0
	if [ "$check" = 1 ]; then
		miss "lfy is on the PATH" "$setup"
	elif [ "$dry_run" = 1 ]; then
		printf 'note: lfy is not installed yet.\n'
	else
		die "lfy is not on the PATH. Run laptop/new-machine.sh."
	fi
fi

ensure "the folder $shown exists" folder_ok folder_apply "$fix"

factory=
if [ "$check" = 1 ]; then
	if [ "$has_lfy" = 1 ] && folder_ok; then
		rc=0
		factory=$(cd "$folder" && lfy factory-folder --check) || rc=$?
		if [ "$rc" = 4 ]; then
			factory=
			miss "the factory of $shown exists" "$fix"
		elif [ "$rc" != 0 ]; then
			die "lfy factory-folder --check failed in $shown"
		elif [ "$has_layer" = 1 ]; then
			label="the web layer is installed and linked to lfy-$dir"
			if sfy-web layer check "$factory"; then
				ok "$label"
			else
				miss "$label" "$fix"
			fi
		fi
	fi
elif [ "$dry_run" = 1 ]; then
	run "$sfy_web" layer install
	printf 'would run: lfy factory-folder --create (in %s)\n' "$shown"
	run "$sfy_web" layer link '~'/.sfy/factories/lfy-"$dir"
else
	run sfy-web layer install
	factory=$(cd "$folder" && run lfy factory-folder --create)
	rc=0
	out=$(run sfy-web layer link "$factory" 2>&1) || rc=$?
	[ -z "$out" ] || printf '%s\n' "$out"
	if [ "$rc" != 0 ]; then
		case $out in
		*"in the way: "*) conflict_hint ;;
		esac
		exit 1
	fi
	ok "the web layer is installed and linked to lfy-$dir"
fi

# A dry run knows no factory folder.
if [ -n "$factory" ] && [ "$has_layer" = 1 ] && layer_is_newer &&
	[ "$(cd "$folder" && lfy lead status)" = running ]; then
	printf 'note: the lead of lfy-%s runs without the newest web layer. ' "$dir"
	printf 'To give it the layer and keep its conversation, run on the VPS: cd %s && lfy restart\n' "$shown"
	if [ -f "$factory/notes.md" ]; then
		printf 'Then ask the lead to copy what still matters in notes.md into its canvas, '
		printf 'because a lead that starts fresh does not read notes.md.\n'
	fi
fi
finish
