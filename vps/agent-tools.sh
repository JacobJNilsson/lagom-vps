#!/bin/sh
# Clone lagom-factory and run its installers, then run its check. Its install.sh --with makes
# each new factory of the machine get the lagom defaults.
#
# Usage: vps/agent-tools.sh [--check] [--dry-run] [--no-check] [--gh-optional]
#                           [--multiplexer tmux|rex] [--lagom-dir DIR]
#   --multiplexer MUX  terminal tool that lagom-factory checks for (default: tmux)
#   --lagom-dir DIR    where the clone lives (default: ~/src/lagom-factory)
#   --check            look for the lagom defaults in ~/.sfy/config.toml and run
#                      lagom-factory's check. A failed check passes its exit code through, and
#                      missing defaults alone exit 1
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

fix="vps/agent-tools.sh --lagom-dir $lagom_dir"

# check_defaults: report whether each new factory of the machine gets the lagom defaults.
check_defaults() {
	cd_rc=0
	sh "$lagom_dir/install.sh" --with --check >/dev/null || cd_rc=$?
	cd_label='~'"/.sfy/config.toml lists the lagom defaults"
	case $cd_rc in
	0) ok "$cd_label" ;;
	3) printf 'note: ~/.sfy/config.toml has its own with list, which stays.\n' ;;
	5) miss "$cd_label" "$fix" ;;
	*) exit "$cd_rc" ;;
	esac
}

if [ "$check" = 1 ]; then
	if [ ! -f "$installer" ]; then
		miss "lagom-factory is not cloned at $lagom_dir" "$fix"
		finish_check
	fi
	# The checks change nothing, so they also run under --dry-run.
	dry_run=0
	check_defaults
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

installer_failed() {
	printf 'The lagom-factory installer failed. Finish the manual steps first: %s\n' "$guide" >&2
	exit 1
}

# run_lagom: run both of lagom-factory's installers, then its check unless --no-check.
# sh runs them, so they need no execute bit.
run_lagom() {
	run sh "$installer" --clone-skills || installer_failed
	rl_rc=0
	run sh "$lagom_dir/install.sh" --with || rl_rc=$?
	# At exit code 3 the with list is the user's own. It stays, and install.sh has named the
	# folder to add.
	case $rl_rc in
	0 | 3) ;;
	*) installer_failed ;;
	esac
	if [ "$no_check" = 0 ] && ! lagom_check; then
		printf 'Fix the items above. The manual steps are in %s\n' "$guide" >&2
		exit 1
	fi
}

clone_lagom
run_lagom
finish
