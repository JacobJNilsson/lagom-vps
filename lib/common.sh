# lib/common.sh: shared helpers for the lagom-vps scripts.
# Source this file. Sourcing runs nothing. It sets check, dry_run, missing and changed.
#
# Helpers:
#   run CMD [ARG...]           run CMD, or print "would run: CMD ARG..." under --dry-run
#   as_root CMD [ARG...]       like run, through sudo when the user is not root
#   priv CMD [ARG...]          run CMD through sudo when not root, even under --dry-run (for reads)
#   probe CMD [ARG...]         run CMD with PATH=$CHECK_PATH when set (read-only checks)
#   have CMD                   succeed when CMD is on PATH
#   ok MESSAGE                 print "ok: MESSAGE"
#   miss MESSAGE FIX           print "MISSING: MESSAGE" and "  fix: FIX", set missing=1
#   ensure LABEL STATE APPLY FIX   report ok, report missing under --check, or run APPLY
#   finish_check               exit 1 when missing=1, else print "ok: nothing is missing"
#   parse_common_flag ARG      consume --check, --dry-run or --help
#   put_file PATH MODE         write stdin to PATH only when the content differs
#                              (redirect with <, a pipe runs it in a subshell and hides changed)
#   put_lines PATH MODE LINE...  like put_file, with the lines as arguments
#   put_own PATH MODE          like put_file, for a file of the current user: no sudo, atomic rename
#   use_local_bin              put $HOME/.local/bin first on PATH
#   user_bus                   set XDG_RUNTIME_DIR when unset, for systemctl --user over SSH
#   factory_command            print the command that runs the factories: lfy or sfy
#   factory_name DIR           print the name of the factory of the folder ~/DIR
#   lead_ready DIR             succeed when the lead of the factory in DIR is ready
#   file_matches PATH          succeed when stdin equals the content of PATH
#   require_os                 fail unless /etc/os-release says Ubuntu 24.04
#   has_ssh_key FILE           succeed when FILE holds at least one SSH public key
#   https_origin URL           succeed when URL is https://HOST or https://HOST:PORT
#   link_secret_valid SECRET   succeed when SECRET has the form of a machine's link secret
#   link_get URL SECONDS       print what sfy-web answers to a GET with the machine's link secret
#
# LAGOM_ROOT prefixes every system path a script writes. Tests set it to a temp folder.

# The sourcing scripts read these variables.
# shellcheck disable=SC2034
check=0
dry_run=0
missing=0
changed=0
root_prefix=${LAGOM_ROOT:-}

die() {
	printf 'error: %s\n' "$*" >&2
	exit 1
}

usage_error() {
	printf 'error: %s\n' "$*" >&2
	printf 'Run with --help for usage.\n' >&2
	exit 2
}

# print_usage FILE: print the comment block at the top of FILE.
print_usage() {
	awk 'NR == 1 { next } /^#/ { sub(/^# ?/, ""); print; next } { exit }' "$1"
}

# parse_common_flag ARG: succeed when ARG is a shared flag and set its variable.
parse_common_flag() {
	case $1 in
	--check) check=1 ;;
	--dry-run) dry_run=1 ;;
	-h | --help)
		print_usage "$0"
		exit 0
		;;
	*) return 1 ;;
	esac
}

have() {
	command -v "$1" >/dev/null 2>&1
}

run() {
	if [ "$dry_run" = 1 ]; then
		printf 'would run: %s\n' "$*"
		return 0
	fi
	"$@"
}

priv() {
	if [ "$(id -u)" = 0 ]; then
		"$@"
	else
		sudo "$@"
	fi
}

as_root() {
	if [ "$dry_run" = 1 ]; then
		printf 'would run: sudo %s\n' "$*"
		return 0
	fi
	priv "$@"
}

probe() {
	if [ -n "${CHECK_PATH:-}" ]; then
		PATH=$CHECK_PATH "$@"
	else
		"$@"
	fi
}

ok() {
	printf 'ok: %s\n' "$1"
}

miss() {
	printf 'MISSING: %s\n' "$1"
	printf '  fix: %s\n' "$2"
	missing=1
}

# ensure LABEL STATE_FN APPLY_FN FIX
ensure() {
	if "$2"; then
		ok "$1"
	elif [ "$check" = 1 ]; then
		miss "$1" "$4"
	else
		"$3"
		if [ "$dry_run" = 1 ]; then
			printf 'plan: %s\n' "$1"
		else
			ok "$1"
		fi
	fi
}

finish_check() {
	if [ "$missing" = 1 ]; then
		exit 1
	fi
	ok "nothing is missing"
	exit 0
}

# finish: end a script in either mode.
finish() {
	if [ "$check" = 1 ]; then
		finish_check
	fi
	ok "done"
}

# file_matches PATH: succeed when stdin equals the content of PATH.
file_matches() {
	fm_tmp=$(mktemp)
	cat >"$fm_tmp"
	if cmp -s "$fm_tmp" "$1" 2>/dev/null; then
		fm_rc=0
	else
		fm_rc=1
	fi
	rm -f "$fm_tmp"
	return "$fm_rc"
}

# put_file PATH MODE: write stdin to PATH when the content differs. Sets changed=1 on a write.
put_file() {
	pf_tmp=$(mktemp)
	cat >"$pf_tmp"
	if file_matches "$1" <"$pf_tmp"; then
		rm -f "$pf_tmp"
		ok "$1 is current"
		return 0
	fi
	as_root mkdir -p "$(dirname "$1")"
	as_root install -m "$2" "$pf_tmp" "$1"
	rm -f "$pf_tmp"
	changed=1
	printf 'changed: %s\n' "$1"
}

# put_lines PATH MODE LINE...: like put_file, with each LINE on its own line.
# It runs in the current shell, so changed=1 survives. A pipe into put_file would lose it.
put_lines() {
	pl_path=$1
	pl_mode=$2
	shift 2
	pl_tmp=$(mktemp)
	printf '%s\n' "$@" >"$pl_tmp"
	put_file "$pl_path" "$pl_mode" <"$pl_tmp"
	rm -f "$pl_tmp"
}

# put_own PATH MODE: write stdin to PATH as the current user when the content differs.
# The temp file lies next to PATH, so the rename is atomic and a crash leaves the old file.
put_own() {
	po_tmp=$(mktemp)
	cat >"$po_tmp"
	if file_matches "$1" <"$po_tmp"; then
		rm -f "$po_tmp"
		ok "$1 is current"
		return 0
	fi
	changed=1
	if [ "$dry_run" = 1 ]; then
		rm -f "$po_tmp"
		printf 'would write: %s\n' "$1"
		return 0
	fi
	mkdir -p "$(dirname "$1")"
	po_new=$(mktemp "$1.XXXXXX")
	# Each step is checked here, because set -e is off when the caller tests put_own.
	if ! { cp "$po_tmp" "$po_new" && chmod "$2" "$po_new" && mv "$po_new" "$1"; }; then
		rm -f "$po_tmp" "$po_new"
		die "cannot write $1"
	fi
	rm -f "$po_tmp"
	printf 'changed: %s\n' "$1"
}

use_local_bin() {
	case $PATH in
	"$HOME/.local/bin" | "$HOME/.local/bin:"*) ;;
	*) PATH=$HOME/.local/bin:$PATH ;;
	esac
	export PATH
}

user_bus() {
	if [ -z "${XDG_RUNTIME_DIR:-}" ]; then
		XDG_RUNTIME_DIR=/run/user/$(id -u)
	fi
	export XDG_RUNTIME_DIR
}

# factory_command: a machine with ~/.local/bin/lfy runs its factories with lfy, and any other
# machine with sfy.
factory_command() {
	# A link without a target counts too, because lagom-factory's install.sh repairs it.
	if [ -e "$HOME/.local/bin/lfy" ] || [ -L "$HOME/.local/bin/lfy" ]; then
		echo lfy
	else
		echo sfy
	fi
}

# factory_name DIR: lfy starts the name of its factories with lfy-.
factory_name() {
	case $(factory_command) in
	lfy) printf 'lfy-%s\n' "$1" ;;
	*) printf '%s\n' "$1" ;;
	esac
}

# lead_ready DIR: "lead status --ready" also exits 0 for "not ready", so compare its text.
lead_ready() {
	lr_status=$(cd "$1" 2>/dev/null && "$(factory_command)" lead status --ready) && [ "$lr_status" = ready ]
}

https_origin() {
	case ${1#https://} in
	"$1" | '' | -* | *[!A-Za-z0-9.:-]*) return 1 ;;
	esac
}

# The secret is 32 random bytes in base64url.
link_secret_valid() {
	case $1 in
	*[!A-Za-z0-9_-]*) return 1 ;;
	esac
	[ "${#1}" = 43 ]
}

# link_get URL SECONDS: the secret reaches curl in a private file, so no process list shows it.
link_get() (
	umask 077
	stored=
	read -r stored <"$HOME/.config/sfy-web/link_secret" || [ -n "$stored" ] || exit 1
	header_dir=$(mktemp -d) || exit 1
	trap 'rm -rf "$header_dir"' EXIT
	trap 'exit 1' HUP INT TERM
	printf 'Authorization: Link %s\n' "$stored" >"$header_dir/header"
	curl -fsS --connect-timeout 15 --max-time "$2" -H "@$header_dir/header" "$1"
)

has_ssh_key() {
	grep -Eq '^(ssh-|ecdsa-|sk-)' "$1" 2>/dev/null
}

# require_os: fail unless the machine runs Ubuntu 24.04. OS_RELEASE overrides the file for tests.
require_os() {
	os_file=${OS_RELEASE:-/etc/os-release}
	[ -r "$os_file" ] || die "cannot read $os_file"
	# shellcheck disable=SC1090
	os_ok=$(
		. "$os_file"
		if [ "${ID:-}" = ubuntu ] && [ "${VERSION_ID:-}" = 24.04 ]; then
			echo yes
		fi
	)
	[ "$os_ok" = yes ] || die "this repo targets Ubuntu 24.04. $os_file says otherwise."
}
