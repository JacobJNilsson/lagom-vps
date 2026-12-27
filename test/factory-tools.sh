#!/bin/sh
# Test vps/factory-tools.sh: check, install, a second run that changes nothing, and the refusals.
set -eu
# shellcheck source=harness.sh
. "$(dirname "$0")/harness.sh"

script=$repo/vps/factory-tools.sh
export OS_RELEASE="$tmp/os-release"
printf 'ID=ubuntu\nVERSION_ID="24.04"\n' >"$OS_RELEASE"
export FAKE_LAGOM_APPARMOR="$tmp/bwrap-profile"
echo "profile bwrap {}" >"$FAKE_LAGOM_APPARMOR"
HOME=$tmp/home
export HOME

sfy=sfy_0.35.1_linux_arm64.tar.gz
release=$tmp/release
mkdir -p "$release"
cp "$repo/test/fakes/sfy" "$release/sfy"
tar -czf "$release/$sfy" -C "$release" sfy
(cd "$release" && sha256sum "$sfy" >checksums.txt)

# fresh_machine: a machine with no tools, whose downloads come from this test.
fresh_machine() {
	reset_state
	rm -rf "$HOME"
	mkdir -p "$HOME"
	echo 0.35.1 >"$FAKE_STATE/sfy-version"
	# shellcheck disable=SC2016
	printf 'mkdir -p "$HOME/.local/bin"\ninstall -m 0755 "%s" "$HOME/.local/bin/claude"\n' \
		"$repo/test/fixtures/home-bin/claude" >"$FAKE_STATE/curl-body-claude.ai"
	mkdir "$FAKE_STATE/curl-body-github.com"
	cp "$release/$sfy" "$release/checksums.txt" "$FAKE_STATE/curl-body-github.com/"
}

run_ft() {
	rc=0
	out=$(sh "$script" "$@" 2>&1) || rc=$?
}

changes='^(apt-get|curl|git|apparmor_parser) |hooks install|sudo ln '

# --check on a fresh machine reports each part, installs nothing and runs no absent tool.
fresh_machine
run_ft --check
[ "$rc" = 1 ] || fail "fresh --check exited $rc, want 1: $out"
for part in "the packages" "the GitHub CLI" "Claude Code" "sfy 0.35.1" "lagom-factory" "the AppArmor" "the sfy hooks"; do
	assert_has "$out" "^MISSING: $part"
done
assert_has "$out" "fix: sfy hooks install"
log_lacks "$changes|^(sfy|claude|bwrap) "
[ -z "$(ls -A "$HOME")" ] || fail "--check wrote under the home"

# --dry-run installs nothing.
run_ft --dry-run
[ "$rc" = 0 ] || fail "--dry-run exited $rc: $out"
assert_has "$out" "would run: sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y bubblewrap"
assert_has "$out" "would run: sfy hooks install"
log_lacks "$changes"
[ -z "$(ls -A "$HOME")" ] || fail "--dry-run wrote under the home"

# A fresh machine gets every tool.
run_ft
[ "$rc" = 0 ] || fail "fresh run exited $rc: $out"
log_has "apt-get install -y bubblewrap socat git jq tmux make curl"
log_has "apt-get install -y gh"
grep -q 'signed-by=.*https://cli.github.com/packages stable main' "$LAGOM_ROOT/etc/apt/sources.list.d/github-cli.list" || fail "wrong apt list"
log_has "curl -fsSL https://claude.ai/install.sh"
log_has "releases/download/v0.35.1/$sfy"
[ -x "$HOME/.local/bin/sfy" ] || fail "sfy is not installed"
[ "$(readlink "$LAGOM_ROOT/usr/local/bin/sfy")" = "$HOME/.local/bin/sfy" ] || fail "sfy is not linked"
[ "$(readlink "$LAGOM_ROOT/usr/local/bin/claude")" = "$HOME/.local/bin/claude" ] || fail "claude is not linked"
log_has "git clone https://github.com/JacobJNilsson/lagom-factory.git $HOME/src/lagom-factory"
cmp -s "$FAKE_LAGOM_APPARMOR" "$LAGOM_ROOT/etc/apparmor.d/bwrap" || fail "the profile is not installed"
log_has "apparmor_parser -r $LAGOM_ROOT/etc/apparmor.d/bwrap"
log_has "sfy hooks install"

run_ft --check
[ "$rc" = 0 ] || fail "--check after a run exited $rc: $out"

# A second run changes nothing.
reset_log
run_ft
[ "$rc" = 0 ] || fail "second run exited $rc: $out"
log_lacks "$changes"
assert_lacks "$out" "^changed:"

# A newer sfy passes. An older one is replaced.
echo 0.100.0 >"$FAKE_STATE/sfy-version"
run_ft --check
[ "$rc" = 0 ] || fail "--check with a newer sfy exited $rc: $out"
echo 0.9.0 >"$FAKE_STATE/sfy-version"
reset_log
run_ft
[ "$rc" = 0 ] || fail "upgrade run exited $rc: $out"
log_has "releases/download/v0.35.1/$sfy"

# A bad checksum stops before sfy lands in ~/.local/bin.
fresh_machine
echo "tampered" >>"$FAKE_STATE/curl-body-github.com/$sfy"
run_ft
[ "$rc" = 1 ] || fail "bad checksum exited $rc, want 1: $out"
assert_has "$out" "checksum of $sfy does not match"
[ ! -e "$HOME/.local/bin/sfy" ] || fail "sfy landed despite a bad checksum"
[ ! -L "$LAGOM_ROOT/usr/local/bin/sfy" ] || fail "sfy was linked despite a bad checksum"

# An x86 machine is refused before any change.
fresh_machine
echo x86_64 >"$HOME/.fake-arch"
run_ft
[ "$rc" = 1 ] || fail "x86 exited $rc, want 1"
assert_has "$out" "x86_64"
log_lacks "$changes"

run_ft --sfy-version latest
[ "$rc" = 2 ] || fail "a bad version exited $rc, want 2"

printf 'factory-tools: ok\n'
