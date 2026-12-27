#!/bin/sh
# Set the global git identity, so that workers can commit.
#
# Usage: vps/git-identity.sh [--check] [--dry-run] --machine NAME [--name TEXT]
#   --machine NAME  machine name: 1 to 16 of a-z, 0-9 and -
#   --name TEXT     display name without a GitHub login (default: the machine name)
#   --check         change nothing, print MISSING with a fix, exit 1 when user.name or
#                   user.email is unset
#   --dry-run       print each command that would change the system
#
# With a gh login, the identity is the GitHub login and its noreply address. Without one, it is
# the display name and the placeholder "<machine>@localhost". A later run with a gh login
# replaces the placeholder. An email address that is not a placeholder stays.
set -eu

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=../lib/common.sh
. "$here/../lib/common.sh"

machine=
display=

while [ "$#" -gt 0 ]; do
	if parse_common_flag "$1"; then
		shift
		continue
	fi
	case $1 in
	--machine | --name)
		[ "$#" -ge 2 ] || usage_error "$1 needs a value"
		case $1 in
		--machine) machine=$2 ;;
		--name) display=$2 ;;
		esac
		shift 2
		;;
	*) usage_error "unknown option: $1" ;;
	esac
done

case $machine in '' | *[!a-z0-9-]*) usage_error "--machine takes 1 to 16 of a-z, 0-9 and -" ;; esac
[ "${#machine}" -le 16 ] || usage_error "--machine takes 1 to 16 of a-z, 0-9 and -"

identity_set() {
	git config --global user.name >/dev/null 2>&1 && git config --global user.email >/dev/null 2>&1
}

# set_identity NAME EMAIL
set_identity() {
	run git config --global user.name "$1"
	run git config --global user.email "$2"
}

if [ "$check" = 1 ]; then
	if identity_set; then
		ok "git identity is set"
	else
		miss "no global git identity" "vps/git-identity.sh --machine $machine"
	fi
	finish_check
fi

email=$(git config --global user.email 2>/dev/null) || email=
if gh auth status >/dev/null 2>&1; then
	case $email in
	'' | *@localhost)
		login=$(gh api user --jq .login)
		id=$(gh api user --jq .id)
		set_identity "$login" "$id+$login@users.noreply.github.com"
		;;
	esac
elif [ -z "$email" ]; then
	set_identity "${display:-$machine}" "$machine@localhost"
fi
if identity_set; then
	ok "git identity is set"
fi
