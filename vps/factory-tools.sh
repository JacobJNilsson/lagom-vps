#!/bin/sh
# Install the tools of a factory machine: packages, GitHub CLI, Claude Code, sfy, a clone of
# lagom-factory, the AppArmor profile for bwrap and the sfy hooks.
#
# Usage: vps/factory-tools.sh [--check] [--dry-run] [--sfy-version X.Y.Z] [--lagom-dir DIR]
#                            [--only sfy]
#   --sfy-version X.Y.Z  sfy release to install (default: 0.45.2). A newer installed sfy passes.
#   --lagom-dir DIR      where the lagom-factory clone lives (default: ~/src/lagom-factory)
#   --only sfy           install sfy alone, without sudo. It exits 3 when the link in
#                        /usr/local/bin needs sudo, and 4 when Claude Code is too old for sfy.
#   --check              change nothing, print MISSING with a fix, exit 1 when anything is missing
#   --dry-run            print each command that would change the system
#
# Run it as your own user. It uses sudo for system files. It logs in to nothing, and it installs
# no Node, Docker or Go. A second run changes nothing. LAGOM_ROOT prefixes system paths, for tests.
set -eu

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=../lib/common.sh
. "$here/../lib/common.sh"
use_local_bin

sfy_version=0.45.2
# The oldest Claude Code that works with this sfy.
sfy_claude=2.1.257
only=
lagom_dir=${HOME:-}/src/lagom-factory

while [ "$#" -gt 0 ]; do
	if parse_common_flag "$1"; then
		shift
		continue
	fi
	case $1 in
	--sfy-version)
		[ "$#" -ge 2 ] || usage_error "--sfy-version needs a value"
		printf '%s\n' "$2" | grep -Eqx '[0-9]+\.[0-9]+\.[0-9]+' || usage_error "--sfy-version must be X.Y.Z"
		sfy_version=$2
		shift 2
		;;
	--only)
		[ "${2:-}" = sfy ] || usage_error "--only takes sfy"
		only=sfy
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

require_os
case $(uname -m) in
aarch64) arch=arm64 ;;
x86_64) arch=amd64 ;;
*) die "this script installs arm64 and amd64 builds. This machine is $(uname -m)." ;;
esac

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

local_bin=$HOME/.local/bin
system_bin=$root_prefix/usr/local/bin
packages="bubblewrap socat git jq tmux make curl"
gh_keyring=$root_prefix/etc/apt/keyrings/githubcli-archive-keyring.gpg
gh_list=$root_prefix/etc/apt/sources.list.d/github-cli.list
gh_line="deb [arch=$arch signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main"
sfy_archive=sfy_${sfy_version}_linux_$arch.tar.gz
sfy_release=https://github.com/JacobJNilsson/simple-factory/releases/download/v$sfy_version
apparmor_source=$lagom_dir/machine/apparmor/bwrap
apparmor_profile=$root_prefix/etc/apparmor.d/bwrap

apt_install() {
	as_root apt-get update
	as_root env DEBIAN_FRONTEND=noninteractive apt-get install -y "$@"
}

# linked NAME: /usr/local/bin/NAME links to ~/.local/bin/NAME.
linked() {
	[ "$(readlink "$system_bin/$1")" = "$local_bin/$1" ]
}

link_bin() {
	if ! linked "$1"; then
		as_root mkdir -p "$system_bin"
		as_root ln -sfn "$local_bin/$1" "$system_bin/$1"
	fi
}

# --- packages ------------------------------------------------------------

packages_ok() {
	for package in $packages; do
		dpkg -s "$package" >/dev/null 2>&1 || return 1
	done
}

packages_apply() {
	# shellcheck disable=SC2086
	apt_install $packages
}

# --- GitHub CLI ----------------------------------------------------------

gh_ok() {
	dpkg -s gh >/dev/null 2>&1
}

gh_apply() {
	# The file exists even when --dry-run skips the download.
	: >"$work/gh.gpg"
	run curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg -o "$work/gh.gpg"
	put_file "$gh_keyring" 0644 <"$work/gh.gpg"
	put_lines "$gh_list" 0644 "$gh_line"
	apt_install gh
}

# --- Claude Code ---------------------------------------------------------

claude_runs() {
	[ -x "$local_bin/claude" ] && "$local_bin/claude" --version >/dev/null 2>&1
}

claude_ok() {
	claude_runs && linked claude
}

claude_apply() {
	if ! claude_runs; then
		run curl -fsSL https://claude.ai/install.sh -o "$work/claude-install.sh"
		run bash "$work/claude-install.sh"
	fi
	link_bin claude
}

# --- sfy -----------------------------------------------------------------

# at_least VERSION LEAST: VERSION is LEAST or newer.
at_least() {
	[ "$(printf '%s\n%s\n' "$2" "$1" | sort -V | head -n 1)" = "$2" ]
}

# sfy_current: the installed sfy has the pinned version or a newer one.
sfy_current() {
	[ -x "$local_bin/sfy" ] || return 1
	installed=$("$local_bin/sfy" --version 2>/dev/null) || return 1
	at_least "$installed" "$sfy_version"
}

sfy_ok() {
	sfy_current && linked sfy
}

# sfy_unproven: vps/self-update.sh changed sfy, and no factory has restarted with it yet. Then
# sfy.prev holds the last sfy that a factory ran, which a new install must not replace.
sfy_unproven() {
	state=$HOME/.local/state/lagom-vps
	due_sfy=
	# The line can lack its end, so the status of read says nothing.
	read -r due_sfy _ 2>/dev/null <"$state/restart-due" || :
	case $due_sfy in '' | -) return 1 ;; esac
	[ ! -s "$state/restart-done" ]
}

sfy_download() {
	run curl -fsSL "$sfy_release/$sfy_archive" -o "$work/$sfy_archive"
	run curl -fsSL "$sfy_release/checksums.txt" -o "$work/checksums.txt"
	if [ "$dry_run" = 0 ]; then
		(cd "$work" && sha256sum --check --ignore-missing checksums.txt) ||
			die "the checksum of $sfy_archive does not match. sfy was not installed."
	fi
	[ ! -x "$local_bin/sfy" ] || sfy_unproven || run cp -p "$local_bin/sfy" "$local_bin/sfy.prev"
	run tar -xzf "$work/$sfy_archive" -C "$work" sfy
	run mkdir -p "$local_bin"
	run install -m 0755 "$work/sfy" "$local_bin/sfy"
}

sfy_apply() {
	if ! sfy_current; then
		sfy_download
	fi
	link_bin sfy
}

# --- lagom-factory -------------------------------------------------------

lagom_ok() {
	[ -d "$lagom_dir/.git" ]
}

lagom_apply() {
	run git clone https://github.com/JacobJNilsson/lagom-factory.git "$lagom_dir"
}

# --- AppArmor ------------------------------------------------------------

# Ubuntu 24.04 blocks the user namespaces of bwrap without this profile.
apparmor_ok() {
	[ -f "$apparmor_source" ] && cmp -s "$apparmor_source" "$apparmor_profile" &&
		have bwrap && bwrap --unshare-user --unshare-net --ro-bind / / true >/dev/null 2>&1
}

apparmor_apply() {
	as_root mkdir -p "$(dirname "$apparmor_profile")"
	as_root install -m 0644 "$apparmor_source" "$apparmor_profile"
	as_root apparmor_parser -r "$apparmor_profile"
}

# --- sfy hooks -----------------------------------------------------------

hooks_ok() {
	grep -qs 'sfy hook --user' "$HOME/.claude/settings.json"
}

hooks_apply() {
	run sfy hooks install
}

fix=vps/factory-tools.sh
if [ "$only" = sfy ]; then
	if [ "$check" = 0 ] && ! sfy_ok; then
		if ! linked sfy; then
			printf 'the link %s/sfy needs sudo, so run vps/factory-tools.sh\n' "$system_bin"
			exit 3
		fi
		claude=$("$local_bin/claude" --version 2>/dev/null | cut -d' ' -f1) || claude=
		if ! at_least "$claude" "$sfy_claude"; then
			printf 'Claude Code %s is older than %s, which sfy %s needs\n' \
				"${claude:-none}" "$sfy_claude" "$sfy_version"
			exit 4
		fi
	fi
	ensure "sfy $sfy_version or newer is installed" sfy_ok sfy_apply "$fix"
	finish
	exit 0
fi
ensure "the packages $packages are installed" packages_ok packages_apply "$fix"
ensure "the GitHub CLI is installed" gh_ok gh_apply "$fix"
ensure "Claude Code is installed" claude_ok claude_apply "$fix"
ensure "sfy $sfy_version or newer is installed" sfy_ok sfy_apply "$fix"
ensure "lagom-factory is cloned at $lagom_dir" lagom_ok lagom_apply "$fix"
ensure "the AppArmor profile lets bwrap run" apparmor_ok apparmor_apply "$fix"
ensure "the sfy hooks are installed" hooks_ok hooks_apply "sfy hooks install"
finish
