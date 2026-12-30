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

# A fresh machine clones lagom-factory, installs, then checks. It gets the with line of the
# lagom defaults and no lfy.
reset_state
run_at
[ "$rc" = 0 ] || fail "fresh run exited $rc: $out"
log_has "git clone https://github.com/JacobJNilsson/lagom-factory.git $dir"
log_has "lagom-install --clone-skills"
log_has "lagom-install --check --multiplexer tmux"
log_lacks "sudo"
config=$HOME/.sfy/config.toml
with_line="with = [\"$dir/defaults\"]"
[ "$(cat "$config")" = "$with_line" ] || fail "a fresh run wrote no with line"
lfy=$HOME/.local/bin/lfy
[ -z "$(find "$HOME" -name lfy)" ] || fail "a fresh run made an lfy"
[ ! -x "$dir/machine/install.sh" ] || fail "the fake installer has an execute bit"
steps=$(grep '^lagom' "$FAKE_LOG")
[ "$steps" = "lagom-install --clone-skills
lagom-root-install --with
lagom-install --check --multiplexer tmux" ] || fail "wrong installer order: $steps"

# --no-check installs and runs no check.
reset_log
run_at --no-check
[ "$rc" = 0 ] || fail "--no-check exited $rc: $out"
log_has "lagom-root-install"
log_lacks "lagom-install --check"

# With an existing clone the script pulls and does not clone. An lfy stays.
mkdir -p "${lfy%/*}"
ln -s "$dir/bin/lfy" "$lfy"
reset_log
run_at --multiplexer rex
[ "$rc" = 0 ] || fail "existing clone run exited $rc: $out"
log_has "git -C $dir pull --ff-only"
log_lacks "git clone"
log_has "lagom-install --check --multiplexer rex"
[ "$(readlink "$lfy")" = "$dir/bin/lfy" ] || fail "a run changed lfy"
[ ! -e "$lfy.bak" ] || fail "a run moved lfy"
rm "$lfy"

# A with list of one's own stays, the run goes on and names the folder to add.
echo 'with = ["/own/base"]' >"$config"
run_at
[ "$rc" = 0 ] || fail "a run with an own with list exited $rc: $out"
assert_has "$out" "has its own with list. Add \"$dir/defaults\" to it.$"
assert_has "$out" "^ok: done$"
log_has "lagom-install --check"

# --check accepts a listed folder and an own with list, and reports a missing line.
for state in listed own-list absent; do
	case $state in
	listed) echo "$with_line" >"$config" ;;
	own-list) echo 'with = ["/own/base"]' >"$config" ;;
	absent) rm "$config" ;;
	esac
	reset_log
	run_at --check
	log_has "^lagom-root-install --with --check$"
	case $state in
	absent)
		[ "$rc" = 1 ] || fail "--check without the line exited $rc, want 1: $out"
		assert_has "$out" "^MISSING: ~/.sfy/config.toml lists the lagom defaults$"
		assert_has "$out" "^  fix: vps/agent-tools.sh --lagom-dir $dir$"
		[ ! -e "$config" ] || fail "--check wrote the config"
		;;
	*)
		[ "$rc" = 0 ] || fail "--check with $state exited $rc: $out"
		assert_lacks "$out" "^MISSING:"
		;;
	esac
done

# A failed "sfy config" stops the run before lagom-factory's check.
reset_log
FAKE_WITH_FAILS=1
export FAKE_WITH_FAILS
run_at
[ "$rc" = 1 ] || fail "a failed with line exited $rc, want 1: $out"
assert_has "$out" "new-machine.md"
log_lacks "lagom-install --check"
unset FAKE_WITH_FAILS
run_at
[ "$rc" = 0 ] || fail "the next run exited $rc: $out"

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
rm -rf "$dir" "$config"
reset_log
run_at --dry-run
[ "$rc" = 0 ] || fail "--dry-run exited $rc: $out"
assert_has "$out" "would run: git clone"
assert_has "$out" "^would run: sh $dir/install.sh --with$"
[ ! -e "$config" ] || fail "--dry-run wrote the config"
[ ! -e "$dir" ] || fail "--dry-run created the clone"

printf 'agent-tools: ok\n'
