# One command for a new machine

`laptop/new-machine.sh` takes a fresh VPS to a machine that runs a first lagom factory and shows in your sfy-web. You run it on your own computer, in a clone of this repo. It works over SSH and stops for a person only at the logins and at a question from the first lead.

## From the Add machine page

sfy-web can add a machine without your computer and without a server login. The **Add machine** page shows one line. Run it in a terminal on the new machine:

```sh
curl -fsSL https://<origin>/join.sh | SFY_JOIN_CODE='ABCD-EFGH' sh
```

`<origin>` is the address of your sfy-web, and the code works for 10 minutes. On Ubuntu 24.04, the setup takes about 30 minutes and runs `vps/here.sh`. The machine links to sfy-web over HTTPS. `sudo` asks for your password when it needs one. You log in to Claude in the factory's Terminal tab on the page. When that tab cannot reach the lead, the lead opens in your terminal instead.

When a step fails, paste the same line again. A linked machine needs no new code.

The setup restarts a running agent when a file that the agent uses changed after its start. It also restarts the agent when sfy-web answers that the machine is not online. That happens when you add a removed machine again. A restart of the agent stops no factory.

The rest of this page describes the setup over SSH, from your own computer.

## What it needs first

- A running VPS with Ubuntu 24.04 on arm64 or amd64. [Stage 2](02-create-instance.md) creates an arm64 one. Its login user runs `sudo` without a password.
- A login to that VPS with an SSH key.
- A login to your sfy-web server, as the user that runs sfy-web. sfy-web is installed there at `~/.local/bin/sfy-web` and runs as the user service `sfy-web.service`. The server has the same CPU architecture as the VPS, because the VPS runs a copy of the server's binary.
- The server's SSH port open to the VPS.

A login is an address such as `ubuntu@203.0.113.7` or a name from your `~/.ssh/config`. The command passes no key file to `ssh` and answers no passphrase prompt. Name a key in your SSH config, and load a key with a passphrase with `ssh-add`:

```
Host my-vps
	HostName 203.0.113.7
	User ubuntu
	IdentityFile ~/.ssh/oci-vps
```

The server's host key must already be known to your computer. Check that `ssh my-server true` asks nothing. For a new VPS, the command accepts the host key on first contact and prints its fingerprint.

## Run it

```sh
laptop/new-machine.sh --vps my-vps --server my-server --name second --factory work
```

| Flag | Meaning |
| --- | --- |
| `--vps LOGIN` | SSH login of the VPS. Required. |
| `--server LOGIN` | SSH login of the sfy-web server. Required. |
| `--name NAME` | Machine name in sfy-web: 1 to 16 of `a-z`, `0-9` and `-`. Required. |
| `--factory DIR` | Folder of the first factory, in the home folder of the VPS: `a-z`, `0-9` and `-`. Required. |
| `--label TEXT` | Name of the machine's owner, at most 40 characters without `"` or `\`. Default: the machine name. |
| `--github` | Also log the VPS in to GitHub. |
| `--no-login` | Open no login and no lead. Stop and print the command that a person runs. |
| `--server-address HOST` | Name or address at which the VPS reaches the server's SSH. Default: what your SSH config gives for `--server`. |
| `--check` | Report what is missing on the VPS and the server. |
| `--dry-run` | Print what the remote scripts would change. |

It runs nine steps:

1. It checks both logins.
2. It copies the scripts of this clone to `~/.local/share/lagom-vps` on the VPS.
3. It sets up the host: firewall check, upgrades, swap, lingering and keys-only SSH. It then tests a new login. When that login fails, it removes the keys-only settings.
4. It installs the tools of [Stage 6](06-agent-tools.md).
5. It logs the VPS in and sets the global git identity. Without a GitHub login, the identity is the label and `NAME@localhost`.
6. It copies sfy-web from the server to the VPS, through your computer.
7. It links the VPS to sfy-web. This changes the server, and restarts sfy-web there when the machine is new. The links of your other machines drop for a moment. It then turns on [automatic updates](#automatic-updates).
8. It installs the web layer of sfy-web and links it into the factory of `--factory`. The layer is a set of prompt and config files. It tells the factory's lead how to answer the sfy-web page and write its canvas.
9. It starts the first factory and starts it again at each boot.

The run ends with `DONE`. Open sfy-web: the factory shows as `second-work`. On a machine that has `~/.local/bin/lfy`, the scripts use `lfy`, and the name of the factory starts with `lfy-`.

The command does not join the VPS to a tailnet. [Stage 5](05-tailscale.md) does that.

## When it stops for a person

- **Claude login.** The owner of the Claude account logs in, in your terminal. Open the address, log in and paste the code. The command reads none of the login's output.
- **GitHub login**, only with `--github`. The owner of the GitHub account opens the address on your computer and enters the one-time code.
- **First lead**, only when the lead needs an answer, such as a first-run dialog of Claude Code. The command opens the lead in a tmux session on the VPS. Answer the dialog, then press Ctrl-b d to leave the lead running.

With `--no-login`, the command opens none of these. It prints the `ssh -t` line for the person and exits with code 3. After the person is done, run the command again. The person runs that line with their own SSH login to the VPS. The command adds no SSH key for anyone.

| Exit code | Meaning |
| --- | --- |
| 0 | Done |
| 1 | Stopped on an error, or `--check` found something missing |
| 2 | Usage error |
| 3 | Waiting for a login or for the first lead |

## Give a running lead the web layer

A lead that the command starts for the first time has the layer. A lead that already runs may lack the newest layer. Step 8 then prints a note, for example for `--factory work`:

```
note: the lead of work runs without the newest web layer. To give it the layer and keep its conversation, run on the VPS: cd ~/work && sfy restart
```

Run the command of the note on the VPS. It restarts only the sfy process, and the lead keeps its conversation.

When the factory folder holds a `notes.md`, the note has a second line. It says to ask the lead to copy what still matters in `notes.md` into its canvas. A lead that starts fresh does not read `notes.md`.

The command never restarts a lead or its sfy process to apply the layer.

## Automatic updates

A machine updates itself. A timer runs `vps/self-update.sh` every 15 to 20 minutes. A run first takes the newest scripts of the public lagom-vps repo from GitHub. It then takes the sfy-web that your server has, also when that version is older. A version waits until it is 15 minutes old on the server. When the machine is behind the server for at least 45 minutes, a version waits only until it is 2 minutes old. When a new sfy-web gets no link, the old one comes back. After 3 such failures, the machine never takes that file again. A run that skips the file for this reason writes `"given_up":true` to `update.json`. A restart of sfy-web stops no factory. A run installs no script with a syntax error. When new scripts reach no result in 3 starts, the machine runs the ones before them until the repo has a newer commit.

A restart of a factory writes a note into the chat of its lead. For that reason, sfy, lagom-factory and the web layer change once a day at most. sfy, lagom-factory, the web layer and the restart of the factories are the daily parts. A run takes them when it is the first one between 03:00 and 05:00 in the machine's time zone. A run also takes them when the last try is more than 26 hours ago, for a machine that is off at night. The first run of a machine only records its time as the last try. The parts run in this order, and a failed part does not stop the next one:

1. **sfy**, in the version that `vps/factory-tools.sh` pins. A newer installed sfy stays. A run skips sfy when Claude Code is too old for that version. When the new sfy does not run, the old one comes back from `~/.local/bin/sfy.prev`. When the link `/usr/local/bin/sfy` is missing, the result is `needs a person`. In that case, run `vps/factory-tools.sh`.
2. **lagom-factory**, from its default branch. A clone with local changes or on another branch stays as it is.
3. **The web layer**, with `sfy-web layer install`.
4. **Restart.** After a change, a run restarts each factory on `~/.config/lagom-vps/autostart` whose sfy process runs. It uses `sfy restart`, or `lfy restart` on a machine that has `lfy`. A restart keeps the lead and the workers. A factory whose lead is not ready does not restart, and its restart waits for a later night. A restart succeeds when the command passes, and then the sfy process runs and the lead is ready within 5 minutes. When the first restart after a change does not succeed, no other factory restarts for that change, also not in a later run. If sfy or lagom-factory changed, the old version comes back, and the run restarts that first factory with it. A clone of lagom-factory with local changes, on another branch or with commits of its own stays as it is. No run takes that pair of versions again until one of them changes.

- Update every part now, at any hour, on the VPS: `systemctl --user start lagom-update-now.service`
- Turn automatic updates off: `touch ~/.config/lagom-vps/no-update`. You can still update now. To turn them on, remove the file.
- Read the last result: `cat ~/.local/state/lagom-vps/update.json`. The journal has the whole run: `journalctl --user -u lagom-update -u lagom-update-now`

## Check a machine

```sh
laptop/new-machine.sh --check --vps my-vps --server my-server --name second --factory work
```

`--check` runs the checks of every step on both machines and changes nothing on them. The scripts run from a temporary folder, which the command removes. Each gap prints as `MISSING` with a fix. A missing GitHub login is a note, not a gap. `--dry-run` opens no login, copies no sfy-web and restarts nothing.

## Run it again

A second run is safe. It does what is missing, applies pending apt upgrades and updates lagom-factory. When the server has another sfy-web, a run copies it to the VPS and restarts the agent.

- Another `--factory` adds that factory to the ones that start at boot.
- The server keeps the label of a machine that it lists.
- A new VPS under the name of an old one has a new key, and the command stops. First remove the old line that ends with `sfy-web-agent@second` from `~/.ssh/authorized_keys` on the server.

## What changes on the server

The command adds one line to `~/.ssh/authorized_keys`, which lets the VPS run `sfy-web node second` and nothing else. It adds a `[[machine]]` table to `~/.config/sfy-web/config.toml`. Before it changes one of these files, it copies the file next to it, for example `config.toml.before-second-20261227T101500Z`. The copies stay until you delete them. A copy of `authorized_keys` ages, so do not put an old one back over newer keys.

## Undo the link

1. On the VPS, stop the agent: `systemctl --user disable --now sfy-web-agent`
2. On the server, delete the line that ends with `sfy-web-agent@second` from `~/.ssh/authorized_keys`.

The server's `config.toml` keeps the `[[machine]]` table. To remove the machine from sfy-web, delete that table and run `systemctl --user restart sfy-web.service` on the server. The factories on the VPS keep running.

The web layer stays in the factory. To remove it, delete its links on the VPS and restart the sfy process. For the factory of `work`:

```sh
layer=$(sfy-web layer path) &&
	find ~/.sfy/factories/work/local -type l -lname "$layer/*" -delete
cd ~/work && sfy restart
```

On a machine that has `lfy`, the folder is `~/.sfy/factories/lfy-work` and the command is `lfy restart`.

A later run of the command with `--factory work` links the layer again.

If something fails, see [Troubleshooting](troubleshooting.md).
