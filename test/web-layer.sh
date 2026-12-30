#!/bin/sh
# Test vps/web-layer.sh: install the web layer and link it into one factory.
set -eu
# shellcheck source=harness.sh
. "$(dirname "$0")/harness.sh"

script=$repo/vps/web-layer.sh
HOME=$tmp/home
export HOME
# Only the fakes hold lfy, sfy and sfy-web, whatever the PATH of this machine holds.
PATH=$repo/test/fakes:/usr/bin:/bin

factory=$HOME/.sfy/factories/lfy-work
shared=$HOME/.local/share/sfy-web/layer
note='^note: the lead of lfy-work runs without the newest web layer\. .* run on the VPS: cd ~/work && lfy restart$'
notes_line='^Then ask the lead to copy what still matters in notes\.md into its canvas,'
writes="^lfy factory-folder --create|^sfy-web layer (install|link)"

fresh_home() {
	reset_state
	rm -rf "$HOME"
	mkdir -p "$HOME"
}

add_tools() {
	mkdir -p "$HOME/.local/bin"
	cp "$repo/test/fixtures/home-bin/lfy" "$repo/test/fixtures/home-bin/sfy-web" "$HOME/.local/bin/"
}

fresh_vps() {
	fresh_home
	add_tools
}

# apply ARG...: run the script for the folder ~/work.
apply() {
	rc=0
	out=$(sh "$script" --factory work "$@" 2>&1) || rc=$?
}

# snapshot: every entry of the home folder with its mode and link target.
snapshot() {
	(cd "$HOME" && find . -printf '%p %m %l\n' | sort)
}

# On a fresh home without the tools and ~/work, --check names what is missing.
fresh_home
apply --check
[ "$rc" = 1 ] || fail "fresh --check exited $rc, want 1: $out"
assert_has "$out" "^MISSING: sfy-web on the VPS has the layer command$"
assert_has "$out" "^MISSING: the folder ~/work exists$"
assert_has "$out" "fix: run laptop/new-machine.sh"
[ -z "$(ls -A "$HOME")" ] || fail "--check wrote a file"

# --dry-run there prints the changes and makes none.
apply --dry-run
[ "$rc" = 0 ] || fail "fresh --dry-run exited $rc: $out"
assert_has "$out" "^note: sfy-web on the VPS has no layer command yet"
assert_has "$out" "^would run: mkdir -p ~/work$"
assert_has "$out" "^plan: the folder ~/work exists$"
assert_has "$out" "^would run: ~/.local/bin/sfy-web layer install$"
assert_has "$out" "^would run: sfy factory-folder --create \(in ~/work\)$"
assert_has "$out" "^would run: ~/.local/bin/sfy-web layer link ~/.sfy/factories/work$"
[ -z "$(ls -A "$HOME")" ] || fail "--dry-run wrote a file"

# A normal run needs sfy-web and sfy, and writes nothing without them.
apply
[ "$rc" = 1 ] || fail "a run without sfy-web exited $rc, want 1: $out"
assert_has "$out" "^error: sfy-web on the VPS has no layer command. Update sfy-web"
[ -z "$(ls -A "$HOME")" ] || fail "a run without sfy-web wrote a file"
add_tools
rm "$HOME/.local/bin/lfy"
rc=0
out=$(PATH=/usr/bin:/bin sh "$script" --factory work 2>&1) || rc=$?
[ "$rc" = 1 ] || fail "a run without sfy exited $rc, want 1: $out"
assert_has "$out" "^error: sfy is not on the PATH. Run laptop/new-machine.sh.$"
[ ! -e "$HOME/work" ] || fail "a run without sfy made ~/work"

# Without lfy, sfy makes the factory, under the folder's name.
apply
[ "$rc" = 0 ] || fail "a run without lfy exited $rc: $out"
log_has "^sfy factory-folder --create \(in $HOME/work\)$"
[ -L "$HOME/.sfy/factories/work/local/prompts/lead-memory.md" ] || fail "sfy's factory has no layer link"
assert_has "$out" "^ok: the web layer is installed and linked to work$"

# An sfy-web without the layer command.
fresh_vps
: >"$FAKE_STATE/sfy-web-old"
apply
[ "$rc" = 1 ] || fail "old sfy-web exited $rc, want 1: $out"
assert_has "$out" "^error: sfy-web on the VPS has no layer command"
apply --dry-run
[ "$rc" = 0 ] || fail "old sfy-web --dry-run exited $rc: $out"
assert_has "$out" "^note: sfy-web on the VPS has no layer command yet"

# --check creates no factory folder.
fresh_vps
mkdir "$HOME/work"
before=$(snapshot)
apply --check
[ "$rc" = 1 ] || fail "--check without a factory exited $rc, want 1: $out"
assert_has "$out" "^MISSING: the factory of ~/work exists$"
[ "$(snapshot)" = "$before" ] || fail "--check wrote a file"
log_lacks "$writes"

# A run makes ~/work, the factory folder and a link for each installed file.
fresh_vps
apply
[ "$rc" = 0 ] || fail "fresh run exited $rc: $out"
[ -d "$HOME/work" ] || fail "no ~/work"
[ "$(cd "$factory/local" && find . -type l | sort)" = "$(cd "$shared" && find . -type f | sort)" ] ||
	fail "the links differ from the installed files: $out"
apply
[ "$rc" = 0 ] || fail "second run exited $rc: $out"
assert_lacks "$out" "^(linked|wrote|changed):"
apply --check
[ "$rc" = 0 ] || fail "--check after a run exited $rc: $out"
reset_log
apply --dry-run
[ "$rc" = 0 ] || fail "--dry-run after a run exited $rc: $out"
log_lacks "$writes"

# --check names a missing link.
rm "$factory/local/prompts/lead-memory.md"
apply --check
[ "$rc" = 1 ] || fail "--check with a missing link exited $rc, want 1: $out"
assert_has "$out" "^missing: $factory/local/prompts/lead-memory.md$"
assert_has "$out" "^MISSING: the web layer is installed and linked to lfy-work$"

# A file in the way stops the run and stays.
echo mine >"$factory/local/prompts/lead-memory.md"
before=$(snapshot)
apply
[ "$rc" = 1 ] || fail "a file in the way exited $rc, want 1: $out"
assert_has "$out" "^in the way: $factory/local/prompts/lead-memory.md$"
assert_has "$out" "^Nothing was changed in $factory. Move these files out of local/"
[ "$(snapshot)" = "$before" ] || fail "a run with a file in the way changed the home folder"

# A local/ that sfy skips has a hint of its own.
fresh_vps
mkdir -p "$factory/local"
chmod 775 "$factory/local"
apply
[ "$rc" = 1 ] || fail "a writable local/ exited $rc, want 1: $out"
assert_has "$out" "Run chmod go-w $factory/local, then run this again.$"
assert_lacks "$out" "Move these files"
[ "$(stat -c %a "$factory/local")" = 775 ] || fail "the mode of local/ changed"
rmdir "$factory/local"
ln -s "$HOME/work" "$factory/local"
apply
[ "$rc" = 1 ] || fail "a linked local/ exited $rc, want 1: $out"
assert_has "$out" "^sfy skips $factory/local, because it is a link. The setup leaves it as it is.$"

# note_after DEFINITION LINK INSTALLED: run with these modification dates, for a lead that runs.
note_after() {
	touch -d "$1" "$factory/definition.toml"
	find "$factory/local" -type l -exec touch -h -d "$2" {} +
	find "$shared" -type f -exec touch -d "$3" {} +
	apply
	[ "$rc" = 0 ] || fail "a run for the note exited $rc: $out"
}

fresh_vps
apply
: >"$factory/definition.toml"
: >"$FAKE_STATE/lead-ready"
# A new link to an older installed file.
note_after 2021-01-01 2022-01-01 2020-01-01
assert_has "$out" "$note"
assert_lacks "$out" "$notes_line"
: >"$factory/notes.md"
apply
assert_has "$out" "$notes_line"
apply --check
[ "$rc" = 0 ] || fail "--check with the note exited $rc: $out"
assert_has "$out" "$note"
# A newer installed file behind an older link.
note_after 2021-01-01 2020-01-01 2022-01-01
assert_has "$out" "$note"
# A file of the factory in local/ does not count.
: >"$factory/local/config.d/70-sfy-web-slots.toml"
note_after 2021-01-01 2020-01-01 2020-01-01
assert_lacks "$out" "$note"
# A lead that does not run takes the layer at its next start.
rm "$FAKE_STATE/lead-ready"
note_after 2021-01-01 2022-01-01 2022-01-01
assert_lacks "$out" "$note"
log_lacks "^lfy restart"

printf 'web-layer: ok\n'
