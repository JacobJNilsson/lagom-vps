#!/bin/sh
# Test vps/agent-tools.sh: clone or pull, run lagom-factory's installer, pass its check through.
set -eu
# shellcheck source=harness.sh
. "$(dirname "$0")/harness.sh"

script=$repo/vps/agent-tools.sh
dir=$tmp/lagom
FAKE_LAGOM_INSTALL=$repo/test/fixtures/fake-lagom-install.sh
FAKE_LAGOM_ROOT_INSTALL=$repo/test/fixtures/fake-lagom-root-install.sh
export FAKE_LAGOM_INSTALL FAKE_LAGOM_ROOT_INSTALL
# The script puts $HOME/.local/bin first on PATH, so no real tool there may shadow a fake.
HOME=$tmp/home
export HOME
mkdir -p "$HOME"

run_at() {
	rc=0
	out=$(sh "$script" --lagom-dir "$dir" "$@" 2>&1) || rc=$?
}

# A fresh machine clones lagom-factory, installs, then checks.
reset_state
run_at
[ "$rc" = 0 ] || fail "fresh run exited $rc: $out"
log_has "git clone https://github.com/JacobJNilsson/lagom-factory.git $dir"
log_has "lagom-install --clone-skills"
log_has "lagom-install --check --multiplexer tmux"
log_lacks "sudo"
lfy=$HOME/.local/bin/lfy
[ "$(readlink "$lfy")" = "$dir/bin/lfy" ] || fail "a fresh run made no lfy link to the clone"
[ -x "$lfy" ] || fail "the lfy link of a fresh run does not work"
[ ! -x "$dir/machine/install.sh" ] || fail "the fake installer has an execute bit"
steps=$(grep '^lagom' "$FAKE_LOG")
[ "$steps" = "lagom-install --clone-skills
lagom-root-install
lagom-install --check --multiplexer tmux" ] || fail "wrong installer order: $steps"

# --no-check installs and runs no check.
reset_log
run_at --no-check
[ "$rc" = 0 ] || fail "--no-check exited $rc: $out"
log_has "lagom-root-install"
log_lacks "lagom-install --check"

# With an existing clone the script pulls and does not clone.
reset_log
run_at --multiplexer rex
[ "$rc" = 0 ] || fail "existing clone run exited $rc: $out"
log_has "git -C $dir pull --ff-only"
log_lacks "git clone"
log_has "lagom-install --check --multiplexer rex"
assert_has "$out" "^ok: ~/.local/bin/lfy exists$"
[ "$(readlink "$lfy")" = "$dir/bin/lfy" ] || fail "a second run changed lfy"
[ ! -e "$lfy.bak" ] || fail "a second run moved lfy"

# A link of one's own is left to lagom-factory's installer, which moves it to lfy.bak.
ln -sfn "$tmp/own-lfy" "$lfy"
run_at
[ "$rc" = 0 ] || fail "a run with an own lfy exited $rc: $out"
[ "$(readlink "$lfy.bak")" = "$tmp/own-lfy" ] || fail "lfy.bak is not the own link"
[ "$(readlink "$lfy")" = "$dir/bin/lfy" ] || fail "lfy does not link to the clone"
rm "$lfy.bak"

# --check names a missing lfy, also when lagom-factory's check passes.
rm "$lfy"
run_at --check
[ "$rc" = 1 ] || fail "--check without lfy exited $rc, want 1: $out"
assert_has "$out" "^MISSING: ~/.local/bin/lfy exists$"
assert_has "$out" "^  fix: vps/agent-tools.sh --lagom-dir $dir$"
[ ! -L "$lfy" ] || fail "--check linked lfy"

# A relative --lagom-dir still gives a link that works.
cd "$tmp"
run_at --lagom-dir relative
[ "$rc" = 0 ] || fail "a relative --lagom-dir exited $rc: $out"
[ -x "$lfy" ] || fail "a relative --lagom-dir gave a link that does not work"
[ ! -e "$lfy.bak" ] || fail "lagom-factory's installer moved the link of a relative --lagom-dir"

# --check passes the installer's exit code through and installs nothing.
reset_log
FAKE_CHECK_RC=1
export FAKE_CHECK_RC
run_at --check
[ "$rc" = 1 ] || fail "--check with a failing installer exited $rc, want 1"
log_lacks "clone-skills"
log_lacks "git"
reset_log
run_at --check --dry-run
[ "$rc" = 1 ] || fail "--check --dry-run with a failing installer exited $rc, want 1: $out"
log_has "lagom-install --check"
unset FAKE_CHECK_RC
run_at --check
[ "$rc" = 0 ] || fail "--check with a passing installer exited $rc: $out"

# --gh-optional turns the gh row into a note, only without a gh login. The message texts
# are those of lagom-factory's requirements function.
FAKE_CHECK_OUT=$tmp/check.out
FAKE_CHECK_RC=1
export FAKE_CHECK_OUT FAKE_CHECK_RC
git_row="MISSING: no global git identity"
gh_row="MISSING: the gh token lacks the workflow scope"
gh_fix="  fix: gh auth refresh -h github.com -s workflow"
gh_note="^note: the gh token lacks the workflow scope. GitHub is optional, so this is no failure.$"

printf '%s\n' "$git_row" "  fix: set the identity" "$gh_row" "$gh_fix" >"$FAKE_CHECK_OUT"
run_at --check --gh-optional
[ "$rc" = 1 ] || fail "both rows exited $rc, want 1: $out"
assert_has "$out" "^$git_row$"
assert_has "$out" "^  fix: set the identity$"
assert_has "$out" "$gh_note"
assert_lacks "$out" "^$gh_row$"
assert_lacks "$out" "gh auth refresh"

printf '%s\n' "$gh_row" "$gh_fix" >"$FAKE_CHECK_OUT"
run_at --check --gh-optional
[ "$rc" = 0 ] || fail "the gh row alone exited $rc, want 0: $out"
assert_has "$out" "$gh_note"
run_at --gh-optional
[ "$rc" = 0 ] || fail "an install with the gh row alone exited $rc: $out"
assert_has "$out" "$gh_note"

: >"$HOME/.fake-gh"
run_at --check --gh-optional
[ "$rc" = 1 ] || fail "the gh row with a gh login exited $rc, want 1: $out"
assert_has "$out" "^$gh_row$"
rm "$HOME/.fake-gh"

run_at --check
[ "$rc" = 1 ] || fail "the gh row without --gh-optional exited $rc, want 1: $out"
assert_has "$out" "^$gh_row$"

# A crash with no MISSING line stays a failure.
: >"$FAKE_CHECK_OUT"
FAKE_CHECK_RC=3
run_at --check --gh-optional
[ "$rc" = 3 ] || fail "a crashing check exited $rc, want 3: $out"
unset FAKE_CHECK_OUT FAKE_CHECK_RC

# --check without a clone reports it as missing.
rm -rf "$dir"
run_at --check
[ "$rc" = 1 ] || fail "--check without a clone exited $rc, want 1"
assert_has "$out" "^MISSING: lagom-factory is not cloned"

# A failing installer stops the script with a pointer to the manual steps.
reset_log
FAKE_INSTALL_RC=1
export FAKE_INSTALL_RC
run_at
[ "$rc" = 1 ] || fail "failing installer exited $rc, want 1"
assert_has "$out" "new-machine.md"
log_lacks "lagom-install --check"
unset FAKE_INSTALL_RC

# A bad multiplexer is a usage error.
run_at --multiplexer screen
[ "$rc" = 2 ] || fail "bad multiplexer exited $rc, want 2"

# --dry-run clones nothing.
rm -rf "$dir" "$lfy"
reset_log
run_at --dry-run
[ "$rc" = 0 ] || fail "--dry-run exited $rc: $out"
assert_has "$out" "would run: git clone"
assert_has "$out" "^would run: ln -s $dir/bin/lfy $lfy$"
[ ! -L "$lfy" ] || fail "--dry-run linked lfy"
[ ! -e "$dir" ] || fail "--dry-run created the clone"

printf 'agent-tools: ok\n'
