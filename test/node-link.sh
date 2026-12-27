#!/bin/sh
# Test vps/node-link.sh: write the agent's files once, and keep the key and foreign lists.
set -eu
# shellcheck source=harness.sh
. "$(dirname "$0")/harness.sh"

script=$repo/vps/node-link.sh
HOME=$tmp/home
export HOME

host=203.0.113.10
host_key="ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFakeHostKeyForTests"
dir=$HOME/.config/sfy-web
sfy_config=$HOME/.sfy/config.toml
unit_file=$HOME/.config/systemd/user/sfy-web-agent.service
list='"~/.ssh", "~/.aws", "~/.gnupg", "~/.netrc", "~/.docker", "~/.kube", "~/.config/gh", "~/.claude.json"'

fresh_vps() {
	reset_state
	rm -rf "$HOME"
	mkdir -p "$HOME"
}

# apply ARG...: run the script with the server's values.
apply() {
	rc=0
	out=$(sh "$script" --server-host "$host" --server-user ubuntu --host-key "$host_key" "$@" 2>&1) || rc=$?
}

modes() {
	stat -c %a "$dir" "$dir/known_hosts" "$dir/agent.toml" | tr '\n' ' '
}

# --check and --dry-run change nothing on a fresh VPS.
fresh_vps
apply --check
[ "$rc" = 1 ] || fail "fresh --check exited $rc, want 1: $out"
[ "$(printf '%s\n' "$out" | grep -c '^MISSING: ')" = 5 ] || fail "want five MISSING lines: $out"
apply --dry-run
[ "$rc" = 0 ] || fail "--dry-run exited $rc: $out"
assert_has "$out" "would write: $unit_file"
log_lacks "^ssh-keygen "
[ -z "$(ls -A "$HOME")" ] || fail "--check or --dry-run wrote a file"

# A fresh VPS gets a key, the pinned host key, agent.toml, deny_read and the unit.
apply
[ "$rc" = 0 ] || fail "fresh run exited $rc: $out"
log_has "^ssh-keygen -t ed25519 -N  -C sfy-web-agent -f $dir/id_ed25519$"
[ "$(cat "$dir/known_hosts")" = "$host $host_key" ] || fail "wrong known_hosts"
[ "$(cat "$dir/agent.toml")" = "host = \"ubuntu@$host\"
sfy = \"$HOME/.local/bin/sfy\"" ] || fail "wrong agent.toml: $(cat "$dir/agent.toml")"
[ "$(modes)" = "700 600 600 " ] || fail "wrong modes: $(modes)"
[ "$(cat "$sfy_config")" = "deny_read = [$list, \"~/.config/sfy-web\"]" ] || fail "wrong sfy config"
grep -qxF 'ExecStart=%h/.local/bin/sfy-web agent' "$unit_file" || fail "wrong unit"
[ ! -e "$HOME/.ssh" ] || fail "the run touched ~/.ssh"
apply --check
[ "$rc" = 0 ] || fail "--check after a run exited $rc: $out"

# A second run keeps the key and changes nothing. It repairs a wider mode.
echo "kept key" >"$dir/id_ed25519"
chmod 644 "$dir/known_hosts" "$dir/agent.toml"
chmod 755 "$dir"
reset_log
apply
[ "$rc" = 0 ] || fail "second run exited $rc: $out"
assert_lacks "$out" "^changed:"
log_lacks "^ssh-keygen "
[ "$(cat "$dir/id_ed25519")" = "kept key" ] || fail "the key was overwritten"
[ "$(modes)" = "700 600 600 " ] || fail "modes not repaired: $(modes)"

# Another port goes into known_hosts and agent.toml.
apply --server-port 2222
[ "$rc" = 0 ] || fail "port 2222 exited $rc: $out"
[ "$(cat "$dir/known_hosts")" = "[$host]:2222 $host_key" ] || fail "wrong known_hosts for port 2222"
grep -qx 'port = 2222' "$dir/agent.toml" || fail "agent.toml lacks the port"

# A config without a top-level list keeps its content below the new line.
printf '[[repo]]\ndeny_read = []\n' >"$sfy_config"
apply
[ "$rc" = 0 ] || fail "a config with a table exited $rc: $out"
[ "$(cat "$sfy_config")" = "deny_read = [$list, \"~/.config/sfy-web\"]
[[repo]]
deny_read = []" ] || fail "wrong sfy config: $(cat "$sfy_config")"

# A list that someone else wrote is reported and left alone, unless it covers the folder.
printf 'deny_read = [\n\t"~/.ssh", # "~/.config/sfy-web"\n]\n' >"$sfy_config"
cp "$sfy_config" "$tmp/config.old"
for mode in --check --dry-run; do
	apply "$mode"
	[ "$rc" = 1 ] || fail "$mode with another list exited $rc, want 1: $out"
	assert_has "$out" "fix: add \"~/.config/sfy-web\" to the deny_read list"
done
apply
[ "$rc" = 1 ] || fail "another list exited $rc, want 1: $out"
assert_has "$out" "^MISSING: deny_read in"
cmp -s "$sfy_config" "$tmp/config.old" || fail "the list was changed"
printf 'deny_read = [\n\t"~/.config/sfy-web",\n]\n' >"$sfy_config"
apply
[ "$rc" = 0 ] || fail "a list with the folder exited $rc: $out"

# Bad values are usage errors.
for bad in "--server-port 70000" "--server-user a@b" "--server-host a_b" "--host-key ssh-rsa"; do
	# shellcheck disable=SC2086
	apply $bad
	[ "$rc" = 2 ] || fail "$bad exited $rc, want 2: $out"
done

printf 'node-link: ok\n'
