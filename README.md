# pbs-vscode-tunnel

Submit a **PBS Pro** job that runs a **VS Code Remote Tunnel** on a compute node, so you can use HPC compute interactively from VS Code (desktop or vscode.dev).

The launcher computes a predictable walltime, submits the job, streams the live log (including the one-time GitHub device-login code), and stops tailing when the job ends.

---

## Repository layout

```text
install.sh              interactive installer (copies files, writes config)
bin/pbs-tunnel          launcher: submits the job and tails its log
pbs/vscode-tunnel.pbs   PBS job script: hosts the tunnel on the compute node
```

The installer copies these into place:

* launcher → `~/.local/bin/pbs-tunnel` (default)
* PBS script → `~/.vscode-tunnel/vscode-tunnel.pbs` (default)
* config → `~/.config/pbs-vscode-tunnel/config.env` (default)

---

## Prerequisites

* PBS Pro with `qsub` and `qstat` (`qselect` used if available).
* Outbound HTTPS from compute nodes to Microsoft's tunnel relays.
* A shared `$HOME` across login and compute nodes (used for persistent state).
* GNU coreutils (`date -d`) on the login node.
* curl or wget only if you let the installer fetch the VS Code CLI.
* A GitHub account for tunnel authentication.

---

## Install

```bash
./install.sh
```

Prompts, in order:

### Paths

* **Install directory** → full path where the `pbs-tunnel` executable goes.
  Default `~/.local/bin`. If that's not on your `PATH`, the installer offers to
  append a line to `~/.bashrc`.
* **Config directory** → where `config.env` lives. Default `~/.config/pbs-vscode-tunnel`.
* **Base directory** → owns the PBS script and state. Default `~/.vscode-tunnel`.
* **Log directory** → per-job logs. Default `~/.vscode-tunnel/logs`.
* **VS Code CLI directory** → folder containing the `code` binary.
  If `code` isn't found, the installer can download and unpack the CLI here.
* **CLI data directory** → GitHub auth token + tunnel registration. Default `~/.vscode/cli`.
  Persistent, so you normally authenticate **once**, not per job.
* **Server data directory** → persistent VS Code server state (machine settings,
  workspace storage, trust decisions). Default `~/.vscode-tunnel/server-data`.
* **Extensions directory** → remote-side extensions. Defaults to
  `~/.vscode-server/extensions` if present (shared with Remote-SSH), otherwise a
  folder under the base dir.

### Tunnel

* **Tunnel name** → fixed name for the tunnel (max 20 chars, letters/digits/hyphens).
  Because the name is stable, VS Code treats every job as the *same* remote:
  workspace trust, recently-opened folders and per-remote settings all persist.

### PBS defaults

* **CPUs (`NCPUS`)** and **memory (`MEM`)** → used to build `qsub -l select=…`.
* **Extra qsub flags** (optional), e.g. `-l place=excl`. Appended verbatim.

### Walltime behaviour

* **Target end-time (`END_TIME`)** → clock time the job should finish by (e.g. `03:00`).
* **End-days (`END_DAYS`)** → consider that clock time up to N days ahead; the
  launcher picks the **latest** occurrence that fits under the cap.
* **Max wall seconds (`MAX_WALL_SECONDS`)** → hard cap (default 72 h = 259200).

### Other

* **Debug default** → whether to keep PBS `.o/.e` files. If off, jobs are
  submitted with `-o /dev/null -e /dev/null`; override per run with `--debug`.

Nothing is written until you confirm the summary. Re-running the installer
updates the installed files and rewrites the config.

---

## How persistence works

* **Consistent identity** — the tunnel keeps one fixed name, so the URL is stable
  (`https://vscode.dev/tunnel/<name>`) and VS Code recognises it as the same
  remote every job: no repeated trust prompts, history preserved.
* **Tunnel registration & login** — stored in the CLI data dir (`~/.vscode/cli`).
  Each job *resumes* the existing registration; the GitHub device flow only runs
  if you've never logged in (or the token expired). The job does **not**
  unregister on exit, so the registration survives between jobs.
* **Server state** — `--server-data-dir` points at one persistent directory on
  shared `$HOME`, so machine settings, workspace storage and extension state
  carry across jobs and across compute nodes.
* **Extensions** — `--extensions-dir` points at your persistent extensions
  folder (shared with Remote-SSH if you use it).

**Concurrent jobs:** one tunnel name can only be hosted by one machine at a
time. The launcher refuses to submit if a job for the same tunnel is already
queued or running; use `--name <other-name>` to run a second tunnel alongside.

---

## Configuration

All defaults live in `~/.config/pbs-vscode-tunnel/config.env`:

```bash
# Directories
BASE_DIR="$HOME/.vscode-tunnel"
LOG_DIR="$HOME/.vscode-tunnel/logs"
CODE_CLI_DIR="$HOME/.vscode_cli"
VSCODE_CLI_DATA_DIR="$HOME/.vscode/cli"          # auth token + tunnel registration
SERVER_DATA_DIR="$HOME/.vscode-tunnel/server-data" # persistent server state
EXT_DIR="$HOME/.vscode-server/extensions"        # remote-side extensions

TUNNEL_NAME="vscode-tunnel"                      # fixed tunnel identity

# PBS defaults
NCPUS=16
MEM="128gb"
QSUB_EXTRA_FLAGS=""                              # e.g. '-l place=excl'

# Walltime
END_TIME="03:00"                                 # target clock time
END_DAYS=1                                       # latest HH:MM up to N days ahead
MAX_WALL_SECONDS=259200                          # 72h hard cap

SCRIPT="$HOME/.vscode-tunnel/vscode-tunnel.pbs"
DEBUG=0                                          # 0: drop .o/.e | 1: keep them
```

**Precedence:** CLI flags > environment variables > config file > built-in defaults.
Use `CONFIG=/path/to/config.env pbs-tunnel …` to point at a different config
(the launcher forwards it to the job).

---

## Usage

```bash
pbs-tunnel [command] [--ncpus N] [--mem SIZE] [--wall HH:MM:SS] \
           [--end-time HH:MM] [--end-days N] [--name NAME] \
           [--script FILE] [--logdir DIR] [--follow] [--debug]
```

Commands:

* *(none)*            submit a tunnel job and stream its log until the tunnel is ready
* `status`            show the tunnel's job, state, URL and log
* `stop`              stop (`qdel`) the tunnel's job

Options:

* `--ncpus N`         CPUs (default from config)
* `--mem SIZE`        memory, e.g. `32gb` (default from config)
* `--end-time HH:MM`  target finish clock time (default `03:00`)
* `--end-days N`      pick the latest end-time up to N days ahead (default `1`)
* `--wall HH:MM:SS`   bypass the above and set a fixed walltime
* `--name NAME`       tunnel name (default from config); use for a second concurrent tunnel
* `--script FILE`     alternate PBS job script
* `--logdir DIR`      log directory
* `--follow`          keep streaming the log after the tunnel is ready
* `--debug`           keep PBS `.o/.e` files in the log dir

The launcher prints the tunnel URL and the resources actually submitted, passes
them into the job (so the log's JobSpec header reports the real values), and
streams the compute-node log — including the GitHub device-login code on first
run. Once the tunnel reports ready it prints the connect URL and **detaches,
leaving the job running**; use `--follow` to keep streaming until the job ends
(Ctrl-C also leaves the job running). Check back with `pbs-tunnel status`, and
bring it down with `pbs-tunnel stop`.

---

## Examples

End at 02:00 tomorrow, 8 CPUs, 32 GB:

```bash
pbs-tunnel --ncpus 8 --mem 32gb --end-time 02:00
```

End at 03:00 as late as possible within 72 h (three days ahead):

```bash
pbs-tunnel --end-time 03:00 --end-days 3
```

Force a 10-hour job and keep `.o/.e`:

```bash
pbs-tunnel --wall 10:00:00 --debug
```

A second tunnel running concurrently:

```bash
pbs-tunnel --name scratch --ncpus 4 --mem 16gb
```

---

## Logs

* Live log: `~/.vscode-tunnel/logs/<PBSID>.log`
* Tunnel URL: `~/.vscode-tunnel/logs/<PBSID>.url`
* PBS `.o/.e`: suppressed by default; with `--debug`, written to the log dir
  (`-j oe`, per-job default filenames).

---

## Connecting

* Browser: `https://vscode.dev/tunnel/<name>`
* VS Code desktop: Remote Explorer → Tunnels, or
  `Remote-Tunnels: Connect to Tunnel…` — the tunnel shows up under its fixed
  name whenever a job is running.

---

## Troubleshooting

* **First-time login** → the job log shows a GitHub device code + URL; approve it
  once and subsequent jobs reuse the stored token.
* **"tunnel already in use"-style errors in the job log** → another live session
  (perhaps on another machine) is hosting the same name; qdel it or use `--name`.
* **No extensions showing** → check the `Extensions` line in the log header; fix
  `EXT_DIR` in the config.
* **Launcher exits with "no longer queued/running and produced no log"** → the
  job died before starting the tunnel; re-run with `--debug` and inspect the
  `.o` file in the log dir.
* **`/dev/null` rejected for outputs** → some sites disallow it; set `DEBUG=1`
  in the config so PBS output goes to the log dir instead.
* **Fresh state wanted** → remove `SERVER_DATA_DIR` (and optionally point
  `EXT_DIR` somewhere new); the next job starts clean.

---

## Uninstall

```bash
rm -f ~/.local/bin/pbs-tunnel
rm -rf ~/.vscode-tunnel
rm -rf ~/.config/pbs-vscode-tunnel
# optional: rm -rf ~/.vscode/cli  (removes tunnel auth/registration)
# remove any PATH lines you added to ~/.bashrc
```
