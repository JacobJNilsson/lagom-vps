#!/bin/sh
# Clone lagom-factory, link lfy and run its installer, then run its check.
#
# Usage: vps/agent-tools.sh [--check] [--dry-run] [--no-check] [--gh-optional]
#                           [--multiplexer tmux|rex] [--lagom-dir DIR]
#   --multiplexer MUX  terminal tool that lagom-factory checks for (default: tmux)
#   --lagom-dir DIR    where the clone lives (default: ~/src/lagom-factory)
#   --check            look for lfy and run lagom-factory's check. A failed check passes its
#                      exit code through, and a missing lfy alone exits 1
#   --dry-run          print each command that would change the system
#   --no-check         install without running lagom-factory's check
#   --gh-optional      without a gh login, a missing gh token scope is a note, not a failure
#
# The script tracks lagom-factory's default branch. It runs no sudo. It does not copy
# lagom-factory's manual steps (apt packages, the AppArmor profile, Go, Claude Code, sfy and
# links). Do those first, from lagom-factory's docs/new-machine.md. See docs/06-agent-tools.md.
set -eu

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=../lib/common.sh
. "$here/../lib/common.sh"
use_local_bin

repo_url=https://github.com/JacobJNilsson/lagom-factory.git
multiplexer=tmux
lagom_dir=${HOME:-}/src/lagom-factory
no_check=0
gh_optional=0

while [ "$#" -gt 0 ]; do
	if parse_common_flag "$1"; then
		shift
		continue
	fi
	case $1 in
	--no-check)
		no_check=1
		shift
		;;
	--gh-optional)
		gh_optional=1
		shift
		;;
	--multiplexer)
		[ "$#" -ge 2 ] || usage_error "--multiplexer needs a value"
		case $2 in
		tmux | rex) multiplexer=$2 ;;
		*) usage_error "--multiplexer must be tmux or rex" ;;
		esac
		shift 2
		;;
	--lagom-dir)
		[ "$#" -ge 2 ] || usage_error "--lagom-dir needs a value"
		lagom_dir=$2
		shift 2
		;;
	*) usage_error "unknown option: $1" ;;
	esac
done

installer=$lagom_dir/machine/install.sh
guide=https://github.com/JacobJNilsson/lagom-factory/blob/main/docs/new-machine.md

# lagom_check: run lagom-factory's check and return its exit code. With --gh-optional and no
# gh login, the gh row is a note, and a check that fails on that row alone passes.
lagom_check() {
	lc_rc=0
	lc_out=$(run sh "$installer" --check --multiplexer "$multiplexer" 2>&1) || lc_rc=$?
	if [ "$gh_optional" = 1 ] && ! gh auth status >/dev/null 2>&1; then
		# The text comes from lagom-factory's requirements function.
		lc_row='MISSING: the gh token lacks the workflow scope'
		if [ "$lc_rc" = 1 ] && [ "$(printf '%s\n' "$lc_out" | grep '^MISSING:')" = "$lc_row" ]; then
			lc_rc=0
		fi
		lc_out=$(printf '%s\n' "$lc_out" | awk -v row="$lc_row" '
			$0 == row {
				print "note: the gh token lacks the workflow scope. GitHub is optional, so this is no failure."
				skip = 1
				next
			}
			skip && /^  fix: / { skip = 0; next }
			{ skip = 0; print }')
	fi
	printf '%s\n' "$lc_out"
	return "$lc_rc"
}

lfy=${HOME:-}/.local/bin/lfy
lfy_label='~'"/.local/bin/lfy exists"
lfy_fix="vps/agent-tools.sh --lagom-dir $lagom_dir"

# A dangling link counts, so a link of one's own is never overwritten here.
lfy_exists() {
	[ -e "$lfy" ] || [ -L "$lfy" ]
}

# link_lfy: link lfy to the clone. lagom-factory's install.sh updates an lfy that exists, but
# creates none. It names the clone by its "pwd" path and moves any other link to lfy.bak,
# so this link uses the same path. A dry run may have no clone to resolve.
link_lfy() {
	ll_dir=$(cd "$lagom_dir" 2>/dev/null && pwd) || ll_dir=$lagom_dir
	run mkdir -p "${lfy%/*}"
	run ln -s "$ll_dir/bin/lfy" "$lfy"
}

if [ "$check" = 1 ]; then
	ensure "$lfy_label" lfy_exists link_lfy "$lfy_fix"
	if [ ! -f "$installer" ]; then
		miss "lagom-factory is not cloned at $lagom_dir" "vps/agent-tools.sh --lagom-dir $lagom_dir"
		finish_check
	fi
	# The check changes nothing, so it also runs under --dry-run.
	dry_run=0
	lagom_check || exit $?
	exit "$missing"
fi

have git || die "git is not installed. Run: sudo apt install git"

# clone_lagom: clone lagom-factory, or fast-forward an existing clone.
clone_lagom() {
	if [ -d "$lagom_dir/.git" ]; then
		run git -C "$lagom_dir" pull --ff-only
	else
		run git clone "$repo_url" "$lagom_dir"
	fi
}

# run_lagom: run both of lagom-factory's installers, then its check unless --no-check.
# sh runs them, so they need no execute bit.
run_lagom() {
	if ! run sh "$installer" --clone-skills || ! run sh "$lagom_dir/install.sh"; then
		printf 'The lagom-factory installer failed. Finish the manual steps first: %s\n' "$guide" >&2
		exit 1
	fi
	if [ "$no_check" = 0 ] && ! lagom_check; then
		printf 'Fix the items above. The manual steps are in %s\n' "$guide" >&2
		exit 1
	fi
}

clone_lagom
ensure "$lfy_label" lfy_exists link_lfy "$lfy_fix"
run_lagom
finish
