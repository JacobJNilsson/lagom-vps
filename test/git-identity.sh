#!/bin/sh
# Test vps/git-identity.sh: a placeholder without a gh login, and its replacement after one.
set -eu
# shellcheck source=harness.sh
. "$(dirname "$0")/harness.sh"

script=$repo/vps/git-identity.sh
HOME=$tmp/home
export HOME
mkdir -p "$HOME"

run_gi() {
	rc=0
	out=$(sh "$script" --machine second "$@" 2>&1) || rc=$?
}

# identity: "name <email>" as git has it.
identity() {
	printf '%s <%s>' "$(git config --global user.name)" "$(git config --global user.email)"
}

run_gi --check
[ "$rc" = 1 ] || fail "--check without an identity exited $rc, want 1: $out"
assert_has "$out" "^MISSING: no global git identity"

# Without a gh login the identity is a placeholder.
run_gi --name "Second user"
[ "$rc" = 0 ] || fail "the run without a gh login exited $rc: $out"
[ "$(identity)" = "Second user <second@localhost>" ] || fail "wrong placeholder: $(identity)"

# A gh login replaces the placeholder.
: >"$HOME/.fake-gh"
run_gi --name "Second user"
[ "$rc" = 0 ] || fail "the run with a gh login exited $rc: $out"
[ "$(identity)" = "octo-user <1234+octo-user@users.noreply.github.com>" ] || fail "not replaced: $(identity)"

# An address that someone set by hand stays.
git config --global user.email someone@example.com
run_gi
[ "$(identity)" = "octo-user <someone@example.com>" ] || fail "a set address changed: $(identity)"

printf 'git-identity: ok\n'
