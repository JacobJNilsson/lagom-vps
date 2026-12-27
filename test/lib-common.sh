#!/bin/sh
# Test lib/common.sh: put_file is idempotent and run honors --dry-run.
set -eu
# shellcheck source=harness.sh
. "$(dirname "$0")/harness.sh"
# shellcheck source=../lib/common.sh
. "$repo/lib/common.sh"

target=$LAGOM_ROOT/etc/example/file.conf

out=$(printf 'one\n' | put_file "$target" 0644)
assert_has "$out" "^changed: "
[ "$(cat "$target")" = one ] || fail "put_file did not write the file"

out=$(printf 'one\n' | put_file "$target" 0644)
assert_has "$out" "^ok: .* is current"
assert_lacks "$out" "^changed"

out=$(printf 'two\n' | put_file "$target" 0644)
assert_has "$out" "^changed: "
[ "$(cat "$target")" = two ] || fail "put_file did not update the file"

# put_lines runs in the current shell, so changed=1 reaches the caller.
changed=0
put_lines "$target" 0644 "three" "four" >/dev/null
[ "$changed" = 1 ] || fail "put_lines did not set changed"
[ "$(cat "$target")" = "three
four" ] || fail "put_lines wrote the wrong content"
changed=0
put_lines "$target" 0644 "three" "four" >/dev/null
[ "$changed" = 0 ] || fail "put_lines changed an identical file"

dry_run=1
marker=$tmp/marker
out=$(run touch "$marker")
assert_has "$out" "^would run: touch "
[ ! -e "$marker" ] || fail "run executed under --dry-run"
out=$(as_root touch "$marker")
assert_has "$out" "^would run: sudo touch "
[ ! -e "$marker" ] || fail "as_root executed under --dry-run"
# shellcheck disable=SC2034
dry_run=0

run touch "$marker"
[ -e "$marker" ] || fail "run did not execute"

out=$(miss "thing" "do it")
assert_has "$out" "^MISSING: thing"
assert_has "$out" "^  fix: do it"

if parse_common_flag --check; then :; else fail "--check not parsed"; fi
[ "$check" = 1 ] || fail "check not set"
if parse_common_flag --other; then fail "--other parsed"; fi

# put_own writes as the current user, in the current shell, so changed=1 reaches the caller.
own=$tmp/home/.config/example/file.conf
printf 'one\n' >"$tmp/in"
reset_log
changed=0
put_own "$own" 0600 <"$tmp/in" >"$tmp/out"
assert_has "$(cat "$tmp/out")" "^changed: "
[ "$changed" = 1 ] || fail "put_own did not set changed"
[ "$(cat "$own")" = one ] || fail "put_own did not write the file"
[ "$(stat -c %a "$own")" = 600 ] || fail "put_own set the wrong mode"
[ "$(ls -A "${own%/*}")" = file.conf ] || fail "put_own left a temp file"
log_lacks "^sudo"
changed=0
put_own "$own" 0600 <"$tmp/in" >"$tmp/out"
assert_has "$(cat "$tmp/out")" "^ok: .* is current"
[ "$changed" = 0 ] || fail "put_own changed an identical file"

dry_run=1
out=$(printf 'two\n' | put_own "$own" 0600)
assert_has "$out" "^would write: "
[ "$(cat "$own")" = one ] || fail "put_own wrote under --dry-run"
dry_run=0

# use_local_bin puts the folder first once.
old_path=$PATH
use_local_bin
use_local_bin
[ "$PATH" = "$HOME/.local/bin:$old_path" ] || fail "use_local_bin gave PATH=$PATH"
PATH=$old_path

# user_bus fills in an unset XDG_RUNTIME_DIR and keeps a set one.
unset XDG_RUNTIME_DIR
user_bus
[ "$XDG_RUNTIME_DIR" = "/run/user/$(id -u)" ] || fail "user_bus did not set XDG_RUNTIME_DIR"
sh -c '[ -n "${XDG_RUNTIME_DIR:-}" ]' || fail "user_bus did not export XDG_RUNTIME_DIR"
XDG_RUNTIME_DIR=$tmp/bus
user_bus
[ "$XDG_RUNTIME_DIR" = "$tmp/bus" ] || fail "user_bus replaced a set XDG_RUNTIME_DIR"

printf 'lib-common: ok\n'
