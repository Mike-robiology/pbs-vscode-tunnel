# pbs-vscode-tunnel

Submit a **PBS Pro** job that runs a **VS Code Remote Tunnel** on a compute node.
The launcher computes a predicatable walltime, submits the job, prints a device-login code, and tails a live log.

---

## Prerequisites

* PBS Pro (or equivalent) with `qsub` and `qstat`.
* Outbound HTTPS from compute nodes to Microsoft’s tunnel relays.
* Bash; curl or wget only if you choose to auto-install the VS Code CLI.
* GitHub account for authentication to the tunnel.

---

## Install (interactive)

The installer writes:

* launcher: default = `~/.local/bin/pbs-tunnel`
* PBS script: default = `~/.vscode-tunnel/vscode-tunnel.pbs`
* config: default = `~/.config/pbs-vscode-tunnel/config.env`

It can also fetch the **VS Code CLI** into a directory you choose.

---

## Installer steps (what each prompt does)

**Paths**

* **Install prefix** → where the `pbs-tunnel` will be placed placed (`<prefix>/bin`). Default `~/.local`.
  If not on your `PATH`, the installer offers to append a line to `~/.bashrc`.
* **Config directory** → where `config.env` will be stored. Default `~/.config/pbs-vscode-tunnel`.
* **Base directory** → owns the PBS script. Default `~/.vscode-tunnel`.
* **Log directory** → where per-job logs live. Default `~/.vscode-tunnel/logs`.
* **VS Code CLI directory** → folder that contains the `code` binary.
  If `code` isn’t on `PATH`, the installer can download and unpack the CLI here.
* **CLI data directory** → VS Code CLI metadata (tokens, etc.). Default `~/.vscode/cli`.
* **Per-job VS Code Server parent** → parent directory for the per-job `VSCODE_AGENT_FOLDER`.
  Default is `$TMPDIR` or `/tmp`. Use a site-specific ephemeral path if preferred.
* **Extensions directory** → remote-side extensions. Defaults to `~/.vscode-server/extensions` if present; otherwise a new folder under the base dir.

**PBS defaults**

* **CPUs (`NCPUS`)** and **memory (`MEM`)** for the job. Used to build the `qsub -l select=…` line.
* **Extra qsub flags** (optional), e.g. `-l place=excl`. Appended verbatim to `qsub`.

**Walltime behaviour**

* **Target end-time (`END_TIME`)** → clock time the job should finish by (e.g. `03:00`).
* **End-days (`END_DAYS`)** → pick that clock time up to N days ahead (1 = next day).
* **Max wall seconds (`MAX_WALL_SECONDS`)** → hard cap (default 72h = 259200).

**Other**

* **Tunnel name prefix** → included in the tunnel’s machine name.
* **Debug default** → whether to keep PBS `.o/.e` files by default. If off, we submit with `-o /dev/null -e /dev/null`. You can override at run-time with `--debug`.

After you confirm the prompts, the installer:

1. writes `config.env` with your choices;
2. generates the PBS job script at `~/.vscode-tunnel/vscode-tunnel.pbs`;
3. generates the launcher at `~/.local/bin/pbs-tunnel` and makes it executable;
4. optionally downloads the VS Code CLI and offers to add its directory to your `PATH`.

You can re-run the installer to change defaults; it won’t remove existing files.

---

## What it does

* Runs `code tunnel` inside a PBS job with a **per-job server identity**.
* Uses **device login** to authenticate; you approve via browser (github required) once per job.
* Sets `--extensions-dir` to your **remote** extensions (default `~/.vscode-server/extensions`).
* Suppresses PBS `.o/.e` by default; `--debug` keeps them.
* Computes walltime to **end at HH\:MM in up to N days**, capped at **72h**.

---

## Configuration

All defaults live in `~/.config/pbs-vscode-tunnel/config.env`.

```bash
# Directories
BASE_DIR="$HOME/.vscode-tunnel"
LOG_DIR="$BASE_DIR/logs"
CODE_CLI_DIR="$HOME/.vscode_cli"
VSCODE_CLI_DATA_DIR="$HOME/.vscode/cli"
AGENT_PARENT="${TMPDIR:-/tmp}"            # parent for per-job VS Code Server dir
EXT_DIR="$HOME/.vscode-server/extensions" # remote-side extensions

# PBS defaults
NCPUS=16
MEM="128gb"
QSUB_EXTRA_FLAGS=""                        # e.g. '-l place=excl'

# Walltime
END_TIME="03:00"                           # target clock time
END_DAYS=1                                 # pick next HH:MM up to N days ahead
MAX_WALL_SECONDS=259200                    # 72h hard cap

# Other
SCRIPT="$BASE_DIR/vscode-tunnel.pbs"
TUNNEL_NAME_PREFIX="vscode-tunnel"
DEBUG=0                                    # 0: drop .o/.e  |  1: keep .o/.e
```

**Precedence:** CLI flags > environment variables > config file > built-in defaults.
Use `CONFIG=/path/to/config.env` to point at a different config.

---

## Usage

```bash
pbs-tunnel [--ncpus N] [--mem SIZE] [--wall HH:MM:SS] \
           [--end-time HH:MM] [--end-days N] \
           [--script FILE] [--logdir DIR] [--debug]
```

* `--ncpus N`         CPUs (default from config)
* `--mem SIZE`        memory, e.g. `32gb` (default from config)
* `--end-time HH:MM`  target finish clock time (default `03:00`)
* `--end-days N`      choose that time up to N days ahead (default `1`)
* `--wall HH:MM:SS`   bypass the above and set a fixed walltime
* `--script FILE`     alternate PBS job script
* `--logdir DIR`      log directory
* `--debug`           keep PBS `.o/.e` (default is to submit with `-o /dev/null -e /dev/null`)

The launcher writes a **JobSpec** header to the log (cpus, mem, walltime, and the human end time), then tails the compute-node log.
It stops tailing when `qstat` reports the job has finished.

---

## Examples

End at 02:00 tomorrow (or within 72h), 8 CPUs, 32 GB:

```bash
pbs-tunnel --ncpus 8 --mem 32gb --end-time 02:00
```

Force a 10-hour job and keep `.o/.e`:

```bash
pbs-tunnel --wall 10:00:00 --debug
```

Extra PBS flags via config:

```bash
# in ~/.config/pbs-vscode-tunnel/config.env
QSUB_EXTRA_FLAGS="-l place=excl"
```

---

## Logs

* Live log: `~/.vscode-tunnel/logs/<PBSID>.log`
* Tunnel URL: `~/.vscode-tunnel/logs/<PBSID>.url`
* `.o/.e`:

  * default: suppressed by submitting with `-o /dev/null -e /dev/null`
  * with `--debug`: we pass `-j oe` and let PBS write them

---

## Extensions

* Extensions are **server-side**.
* By default the job uses `--extensions-dir ~/.vscode-server/extensions`, which is where Remote-SSH installs remote extensions on the login node. Because `$HOME` is shared, the job reuses them on compute nodes.
* If that directory doesn’t exist, an empty one is created; the tunnel still works (without extras until you install them).

Change `EXT_DIR` in the config if needed.

---

## Device login

Each job prints a **GitHub device code** and URL near the top of the log. Open the URL and enter the code to approve the session.
No persistent token reuse is attempted.

---

## Troubleshooting

* **No extensions showing** → check `Extensions dir` in the log header; set `EXT_DIR` in the config if wrong.
* **Log not streaming** → the job may still be queued; the launcher keeps tailing until PBS starts it.
* **`/dev/null` rejected for outputs** → use `--debug` (or set `DEBUG=1` in config) and ignore PBS `.o/.e`.

---

## Uninstall

```bash
rm -f ~/.local/bin/pbs-tunnel
rm -rf ~/.vscode-tunnel
rm -rf ~/.config/pbs-vscode-tunnel
# remove any PATH lines you added to ~/.bashrc
```
