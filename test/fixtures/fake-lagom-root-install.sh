#!/bin/sh
# Stand-in for lagom-factory's install.sh. It logs its call. Like the real one, it links
# lagom-trust into ~/.local/bin, and lfy only when something is at ~/.local/bin/lfy.
# Anything else at a link's path moves to PATH.bak.
set -eu
printf 'lagom-root-install\n' >>"$FAKE_LOG"
repo=$(cd "$(dirname "$0")" && pwd)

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
