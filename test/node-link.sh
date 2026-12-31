#!/bin/sh
# Test vps/node-link.sh: write the agent's files once, keep the key and foreign lists, start
# the agent and accept only a link that stays up.
set -eu
# shellcheck source=harness.sh
. "$(dirname "$0")/harness.sh"

script=$repo/vps/node-link.sh
HOME=$tmp/home
export HOME
unset XDG_RUNTIME_DIR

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
[ "$(printf '%s\n' "$out" | grep -c '^MISSING: ')" = 6 ] || fail "want six MISSING lines: $out"
# Without the unit, the check reports the unit once and looks at no agent and no link.
[ "$(printf '%s\n' "$out" | grep -c '^MISSING: .*unit')" = 1 ] || fail "want one line on the unit: $out"
assert_lacks "$out" "link to the server"
log_lacks "^(ps|ss) "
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
log_lacks "^systemctl .*(enable|start)"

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
for bad in "--server-port 70000" "--server-user a@b" "--server-host a_b" "--host-key ssh-rsa" "--start --check"; do
	# shellcheck disable=SC2086
	apply $bad
	[ "$rc" = 2 ] || fail "$bad exited $rc, want 2: $out"
done

# --- start, link and --check ---------------------------------------------

started=$FAKE_STATE/started-sfy-web-agent.service

# linked_vps: a VPS with the agent's files and binary, all older than any start of the agent.
linked_vps() {
	fresh_vps
	apply
	echo "fake private key" >"$dir/id_ed25519"
	mkdir -p "$HOME/.local/bin"
	echo "fake binary" >"$HOME/.local/bin/sfy-web"
	chmod 755 "$HOME/.local/bin/sfy-web"
	touch -d '2020-01-01' "$HOME/.local/bin/sfy-web" "$dir/agent.toml" "$dir/known_hosts" \
		"$dir/id_ed25519" "$unit_file"
	reset_log
}

running() {
	: >"$FAKE_STATE/svc-sfy-web-agent.service"
	touch -d "$1" "$started"
}

start_agent() {
	rc=0
	out=$(sh "$script" --start --server-host "$host" "$@" 2>&1) || rc=$?
}

# link STATE...: add one line per poll to the fake link.
link() {
	printf '%s\n' "$@" >>"$FAKE_STATE/link"
}

# cycle STATE LAST: 70 polls of an ssh child whose age rises to LAST and starts again at 0.
cycle() {
	awk -v state="$1" -v period="$(($2 + 5))" \
		'BEGIN { for (i = 0; i < 70; i++) print (i * 5) % period, state }' >"$FAKE_STATE/link"
}

polls() {
	grep -c '^ps ' "$FAKE_LOG"
}

# Early refusals after a restart end with a link that stays up.
linked_vps
link "3 est" "8 est" "" "2 est"
awk 'BEGIN { for (age = 0; age <= 95; age += 5) print age, "est" }' >>"$FAKE_STATE/link"
start_agent
[ "$rc" = 0 ] || fail "--start exited $rc: $out"
assert_has "$out" "^ok: the link stays up$"
assert_has "$out" "^The link is not up yet \(30 s of 300 s\)\.$"
[ "$(polls)" = 23 ] || fail "want success at the first age of 90, got $(polls) polls"
log_has "^systemctl --user daemon-reload \(XDG_RUNTIME_DIR=/run/user/$(id -u)\)$"
log_has "^systemctl --user enable sfy-web-agent.service "
log_has "^systemctl --user start sfy-web-agent.service "
log_has "^ss -Htnp state established dport = :22$"

# Ssh children that never reach 90 s fail at 300 s and show the journal.
linked_vps
cycle est 40
echo "nodeagent: link ended (refused)" >"$FAKE_STATE/journal"
start_agent
[ "$rc" = 1 ] || fail "short links exited $rc, want 1: $out"
assert_has "$out" "\(300 s of 300 s\)"
assert_has "$out" "nodeagent: link ended"
assert_has "$out" "did not stay up within 300 s"
[ "$(polls)" = 61 ] || fail "want 61 polls, got $(polls)"
log_has "^journalctl --user -u sfy-web-agent.service -n 5 "

# An ssh child that waits for an answer is no link at any age.
linked_vps
cycle syn 125
start_agent --server-port 2222
[ "$rc" = 1 ] || fail "a silent server exited $rc, want 1: $out"
log_has "^ss -Htnp state established dport = :2222$"

# --check looks once and wants an established connection and an age of 90 s.
linked_vps
running now
for state in "120 syn" "40 est" "89 est" ""; do
	echo "$state" >"$FAKE_STATE/link"
	apply --check
	[ "$rc" = 1 ] || fail "--check at '$state' exited $rc, want 1: $out"
	assert_has "$out" "^MISSING: the link to the server stays up$"
done
echo "90 est" >"$FAKE_STATE/link"
apply --check
[ "$rc" = 0 ] || fail "--check with a link exited $rc: $out"
log_lacks "^(sleep|journalctl) |^systemctl .*(enable|start|restart) "

# A file that changed after the start of the agent gives one restart.
for file in "$HOME/.local/bin/sfy-web" "$dir/agent.toml" "$dir/known_hosts" "$dir/id_ed25519" "$unit_file"; do
	linked_vps
	running '2021-01-01'
	touch "$file"
	echo "90 est" >"$FAKE_STATE/link"
	apply --check
	[ "$rc" = 1 ] || fail "--check with a newer $file exited $rc, want 1: $out"
	assert_has "$out" "^MISSING: the agent started after"
	echo "90 est" >"$FAKE_STATE/link"
	start_agent
	[ "$rc" = 0 ] || fail "--start with a newer $file exited $rc: $out"
	[ "$(grep -c '^systemctl --user restart ' "$FAKE_LOG")" = 1 ] || fail "want one restart for $file"
done

# An agent that started after every file keeps running.
linked_vps
running '2021-01-01'
echo "90 est" >"$FAKE_STATE/link"
start_agent
[ "$rc" = 0 ] || fail "--start with a current agent exited $rc: $out"
# Over SSH, the script asks the server nothing.
log_lacks "^curl |^systemctl --user (start|restart) "

# --dry-run starts nothing and does not wait.
linked_vps
start_agent --dry-run
[ "$rc" = 0 ] || fail "--start --dry-run exited $rc: $out"
assert_has "$out" "would run: systemctl --user start sfy-web-agent.service"
log_lacks "^(ps|ss) |^systemctl --user (daemon-reload|enable|start) "

# --- the link over HTTPS -------------------------------------------------

url=https://sfy.example.com
secret=abcdefghijklmnopqrstuvwxyzABCDEFGHIJ012345_
served=$FAKE_STATE/curl-body-sfy.example.com

# apply_link SECRET ARG...: run the script with the HTTPS link and SECRET on stdin.
apply_link() {
	given=$1
	shift
	rc=0
	out=$(printf '%s\n' "$given" | sh "$script" --link "$url" "$@" 2>&1) || rc=$?
}

# session ONLINE AGE: what the server answers about the link of this machine.
session() {
	mkdir -p "$served"
	printf 'NAME=second\nONLINE=%s\nSINCE=%s\n' "$1" "$(($(date +%s) - $2))" >"$served/state"
}

start_link() {
	rc=0
	out=$(sh "$script" --start --link "$url" 2>&1) || rc=$?
}

fresh_vps
apply_link "$secret"
[ "$rc" = 0 ] || fail "--link exited $rc: $out"
[ "$(cat "$dir/link_secret")" = "$secret" ] || fail "wrong link_secret"
[ "$(stat -c %a "$dir" "$dir/link_secret" | tr '\n' ' ')" = "700 600 " ] || fail "the secret is not private"
[ "$(cat "$dir/agent.toml")" = "link = \"$url\"
sfy = \"$HOME/.local/bin/sfy\"" ] || fail "wrong agent.toml: $(cat "$dir/agent.toml")"
[ "$(cd "$dir" && echo ./*)" = "./agent.toml ./link_secret" ] || fail "--link wrote other files"
[ "$(cat "$sfy_config")" = "deny_read = [$list, \"~/.config/sfy-web\"]" ] || fail "wrong sfy config"
[ -e "$unit_file" ] || fail "no unit"
assert_lacks "$out" "$secret"
log_lacks "$secret"

for bad in "--link http://sfy.example.com" "--link $url/path" "--server-host $host"; do
	# shellcheck disable=SC2086
	apply_link "$secret" $bad
	[ "$rc" = 2 ] || fail "$bad exited $rc, want 2: $out"
done
apply_link "not a secret"
[ "$rc" = 2 ] || fail "a bad secret exited $rc, want 2: $out"

# --start waits for a session that is 90 s old, of an agent that is that old too.
for case in "no 500 1000" "yes 40 1000" "yes 500 40"; do
	read -r online session_age agent_age <<EOF
$case
EOF
	session "$online" "$session_age"
	echo "$agent_age" >"$FAKE_STATE/agent-age"
	start_link
	[ "$rc" = 1 ] || fail "--start with '$case' exited $rc, want 1: $out"
done
rm "$FAKE_STATE/agent-age"
session yes 90
reset_log
start_link
[ "$rc" = 0 ] || fail "--start --link exited $rc: $out"
log_has "^curl .* $url/api/node/link/state$"
log_lacks "$secret|^ss "
[ "$(cat "$FAKE_STATE/curl-header")" = "Authorization: Link $secret" ] || fail "wrong header file"
[ "$(stat -c %a "$FAKE_STATE/curl-header")" = 600 ] || fail "the header file is not private"
[ ! -e "$(dirname "$(cat "$FAKE_STATE/curl-header-file")")" ] || fail "the header folder stayed"

# A new secret restarts the agent that runs.
mkdir -p "$HOME/.local/bin"
touch -d 2020-01-01 "$dir/agent.toml" "$unit_file"
apply_link "new-$(printf '%s' "$secret" | cut -c5-)"
touch -d 2021-01-01 "$started"
touch "$dir/link_secret"
reset_log
start_link
[ "$rc" = 0 ] || fail "--start after a new secret exited $rc: $out"
log_has "^systemctl --user restart sfy-web-agent.service "

# A running agent with current files restarts only when the server answers that it is not
# online. curl exits 7 without an answer, and 22 when the server refuses the secret.
touch -d 2020-01-01 "$dir/link_secret"
for case in "no 0 1" "yes 0 0" "no 7 0" "no 22 0"; do
	read -r online curl_exit restarts <<EOF
$case
EOF
	session "$online" 40
	rm -f "$FAKE_STATE/curl-exit"
	[ "$curl_exit" = 0 ] || echo "$curl_exit" >"$FAKE_STATE/curl-exit"
	running 2021-01-01
	reset_log
	start_link
	[ "$(grep -c '^systemctl --user restart ' "$FAKE_LOG")" = "$restarts" ] ||
		fail "want $restarts restarts with '$case': $out"
done

# --dry-run prints that restart and makes none.
rm "$FAKE_STATE/curl-exit"
running 2021-01-01
reset_log
out=$(sh "$script" --start --dry-run --link "$url" 2>&1) || fail "--start --dry-run --link failed: $out"
assert_has "$out" "would run: systemctl --user restart sfy-web-agent.service"
log_lacks "^systemctl --user restart "

printf 'node-link: ok\n'
