# Stage 6: agent tools

This stage hands the machine to lagom-factory. `vps/agent-tools.sh` clones lagom-factory and runs its installer. lagom-factory owns the steps, so this repo links them and does not copy them.

lagom-factory's [new-machine.md](https://github.com/JacobJNilsson/lagom-factory/blob/main/docs/new-machine.md) is the source of truth. Read its Linux list before you run the script. The list was read on 2026-11-19 and may have changed since.

## Install the tools

```sh
vps/factory-tools.sh --check
vps/factory-tools.sh
```

This script is the way to do steps 1, 3, 4 and 6 of lagom-factory's Linux list: the apt packages with `gh`, the AppArmor profile, Claude Code and sfy. It also clones lagom-factory and runs `sfy hooks install`. Run it as your own user. It uses sudo for system files, logs in to nothing and installs no Go.

## Do the manual steps first

lagom-factory's installer installs Go tools and links skills. It installs no apt packages, no Go, no Claude Code and no sfy. Without Go, it stops at once. Work through the Linux list in [new-machine.md](https://github.com/JacobJNilsson/lagom-factory/blob/main/docs/new-machine.md) up to the installer step:

1. The sandbox packages: `bubblewrap`, `socat`, `git` and `gh`.
2. The AppArmor profile for `bwrap`. Ubuntu 24.04 blocks unprivileged user namespaces without it.
3. Go in `/usr/local/go` and Claude Code, then run `claude` once to log in.
4. A terminal tool: tmux, or Rex.
5. sfy, and the links into `/usr/local/bin`.
6. The `PATH` entries for `~/.local/bin`, `/usr/local/go/bin` and `~/go/bin`.
7. A global git identity.
8. `gh auth login`, with the `workflow` scope.

`vps/factory-tools.sh` does items 1, 2 and 5, installs Claude Code from item 3 and installs tmux from item 4. The rest is yours.

Four of these need you: the `claude` login, `gh auth login`, the git identity and the choice of terminal tool. This repo uses tmux by default. It is one apt package, and Rex has no public Linux install doc. If you use Rex, install it and pass `--multiplexer rex` below. lagom-factory's [No Rex? Use tmux](https://github.com/JacobJNilsson/lagom-factory/blob/main/README.md#no-rex-use-tmux) section covers the tmux setup.

## Run the script

```sh
vps/agent-tools.sh --check
vps/agent-tools.sh
```

The script needs no sudo. It does two things:

1. It clones lagom-factory into `~/src/lagom-factory`, or runs `git pull --ff-only` when the clone exists. It tracks the default branch. Use `--lagom-dir DIR` to pick another folder.
2. It runs `machine/install.sh --clone-skills`, then lagom-factory's `install.sh --with`, then `machine/install.sh --check --multiplexer tmux`. It runs each with `sh`.

`install.sh --with` writes a `with` line into `~/.sfy/config.toml`. With that line, each new factory of the machine gets the lagom defaults, and plain `sfy` starts it. A `with` list of your own stays, and the script names the folder to add to it. The scripts of this repo start each factory with `sfy`. A machine that has `~/.local/bin/lfy` keeps it, and the scripts start its factories with `lfy`.

`--check` on this script looks for the lagom defaults in `~/.sfy/config.toml` and runs lagom-factory's check. It lists each missing item with its fix. A failed check passes its exit code through, and missing defaults alone exit 1. `--multiplexer rex` swaps tmux for Rex.

`--no-check` installs without the check. `--gh-optional` is for a machine without a GitHub login: the missing `workflow` scope of the gh token shows as a note and does not fail the check. With a gh login, the missing scope still fails it.

The run ends with `ok: nothing is missing` from lagom-factory's check. If it lists items, fix them in order and run the script again. A second run is safe.

## How many workers fit

The free shape has 12 GB of RAM. lagom-factory's default is four workers at once, and four Claude Code workers plus Go builds may run out of memory on 12 GB. This repo has not measured a safe number. Start with fewer workers, watch `free -h` and raise the number if memory stays free. The swap file from [Stage 4](04-host-setup.md) softens spikes but does not replace RAM.

## Next

Install a factory and start it. Follow [Start your first factory](https://github.com/JacobJNilsson/lagom-factory/blob/main/README.md#start-your-first-factory) in lagom-factory's README.

If something fails, see [Troubleshooting](troubleshooting.md).

Last checked: 2026-11-19.
