#!/bin/sh
# Stand-in for lagom-factory's install.sh. It logs its call. Like the real one, it links
# lagom-trust into ~/.local/bin, and lfy only when something is at ~/.local/bin/lfy. Anything
# else at a link's path moves to PATH.bak.
#
# --with also writes the with line into ~/.sfy/config.toml. It exits 3 when the file has a with
# list without this clone's defaults/, and 4 when FAKE_WITH_FAILS is set, as after a failed
# "sfy config". --with --check writes nothing, and exits 0, 5 or 3 for listed, absent and
# own-list.
set -eu
printf 'lagom-root-install%s\n' "${*:+ $*}" >>"$FAKE_LOG"
repo=$(cd "$(dirname "$0")" && pwd)
config=$HOME/.sfy/config.toml

with_state() {
	if ! grep -qs '^with *=' "$config"; then
		echo absent
	elif grep -qF "\"$repo/defaults\"" "$config"; then
		echo listed
	else
		echo own-list
	fi
}

if [ "$*" = "--with --check" ]; then
	state=$(with_state)
	echo "with: $state"
	case $state in
	listed) exit 0 ;;
	absent) exit 5 ;;
	*) exit 3 ;;
	esac
fi

link() {
	src=$repo/bin/$1
	dst=$HOME/.local/bin/$1
	if [ -L "$dst" ] && [ "$(readlink "$dst")" = "$src" ]; then
		return 0
	fi
	if [ -e "$dst" ] || [ -L "$dst" ]; then
		mv "$dst" "$dst.bak"
	fi
	mkdir -p "$HOME/.local/bin"
	ln -s "$src" "$dst"
}

link lagom-trust
if [ -e "$HOME/.local/bin/lfy" ] || [ -L "$HOME/.local/bin/lfy" ]; then
	link lfy
fi

[ "${1:-}" = --with ] || exit 0
if [ -n "${FAKE_WITH_FAILS:-}" ]; then
	echo "restored: $config is as before, because sfy config failed:" >&2
	exit 4
fi
case $(with_state) in
listed) echo "ok: $config already lists $repo/defaults" ;;
own-list)
	printf '%s/.sfy/config.toml has its own with list. Add "%s" to it.\n' '~' "$repo/defaults" >&2
	exit 3
	;;
absent)
	mkdir -p "$HOME/.sfy"
	printf 'with = ["%s/defaults"]\n' "$repo" >>"$config"
	echo "added: the with line for $repo/defaults to $config"
	;;
esac
