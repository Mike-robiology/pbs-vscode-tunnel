#!/usr/bin/env bash
set -euo pipefail

echo "=== pbs-vscode-tunnel • Interactive installer ==="

# ---------- helpers ----------
ask() { # ask "Prompt" "default"
  local p="$1" d="${2-}" r
  if [[ -n "$d" ]]; then read -r -p "$p [$d]: " r || true; echo "${r:-$d}"; else read -r -p "$p: " r || true; echo "$r"; fi
}
ask_yn() { # ask_yn "Prompt" "y|n"
  local p="$1" def="${2:-y}" r show; show=$( [[ "$def" == y ]] && echo "Y/n" || echo "y/N" )
  read -r -p "$p [$show]: " r || true; r="${r:-$def}"; [[ "${r,,}" =~ ^y(es)?$ ]]
}
valid_hhmm() { [[ "$1" =~ ^([01]?[0-9]|2[0-3]):[0-5][0-9]$ ]]; }
valid_int()   { [[ "$1" =~ ^[0-9]+$ ]]; }

require_cmd() { command -v "$1" >/dev/null 2>&1; }

# ---------- gather answers ----------
USER_HOME="$HOME"

PREFIX=$(ask "Install prefix for executables (creates <prefix>/bin)" "$USER_HOME/.local")
BIN_DIR="$PREFIX/bin"; mkdir -p "$BIN_DIR"

CONFIG_DIR=$(ask "Config directory" "$USER_HOME/.config/pbs-vscode-tunnel")
mkdir -p "$CONFIG_DIR"

BASE_DIR=$(ask "Base working directory (PBS script + state)" "$USER_HOME/.vscode-tunnel")
LOG_DIR=$(ask "Log directory" "$BASE_DIR/logs"); mkdir -p "$BASE_DIR" "$LOG_DIR"

CODE_CLI_DIR=$(ask "Directory for VS Code CLI ('code' binary)" "$USER_HOME/.vscode_cli")
VSCODE_CLI_DATA_DIR=$(ask "CLI data directory (tokens/metadata)" "$USER_HOME/.vscode/cli")

AGENT_PARENT_DEF="${TMPDIR:-$USER_HOME/tmp}"
AGENT_PARENT=$(ask "Per-job VS Code Server parent directory" "$AGENT_PARENT_DEF")

if [[ -d "$USER_HOME/.vscode-server/extensions" ]]; then
  EXT_DIR_DEF="$USER_HOME/.vscode-server/extensions"
elif [[ -d "$USER_HOME/.vscode-server-insiders/extensions" ]]; then
  EXT_DIR_DEF="$USER_HOME/.vscode-server-insiders/extensions"
else
  EXT_DIR_DEF="$BASE_DIR/extensions"
fi
EXT_DIR=$(ask "Extensions directory (shared/persistent)" "$EXT_DIR_DEF"); mkdir -p "$EXT_DIR" || true

NCPUS=$(ask "Default CPUs per job" "16"); valid_int "$NCPUS" || { echo "Invalid integer for CPUs"; exit 1; }
MEM=$(ask "Default memory per job (e.g. 32gb, 128gb)" "128gb")

QSUB_EXTRA_FLAGS=$(ask "Extra qsub flags (space-separated or blank)" "")

END_TIME=$(ask "Target end-time (HH:MM)" "03:00"); valid_hhmm "$END_TIME" || { echo "Invalid HH:MM"; exit 1; }
END_DAYS=$(ask "Consider end-time up to N days ahead" "1"); valid_int "$END_DAYS" || { echo "Invalid integer for days"; exit 1; }
MAX_WALL_SECONDS=$(ask "Max walltime seconds cap (72h=259200)" "259200"); valid_int "$MAX_WALL_SECONDS" || { echo "Invalid integer seconds"; exit 1; }

DEBUG_DEFAULT="n"; ask_yn "Enable DEBUG by default (let PBS write .o/.e files)?" "$DEBUG_DEFAULT" && DEBUG=1 || DEBUG=0

# Paths for outputs
SCRIPT_DEST="$BASE_DIR/vscode-tunnel.pbs"
LAUNCHER_DEST="$BIN_DIR/pbs-tunnel"
CONFIG_FILE="$CONFIG_DIR/config.env"

# ---------- write config ----------
cat > "$CONFIG_FILE" <<EOF
# ===== pbs-vscode-tunnel config (generated) =====
BASE_DIR="$BASE_DIR"
LOG_DIR="$LOG_DIR"
CODE_CLI_DIR="$CODE_CLI_DIR"
VSCODE_CLI_DATA_DIR="$VSCODE_CLI_DATA_DIR"
AGENT_PARENT="$AGENT_PARENT"
EXT_DIR="$EXT_DIR"

NCPUS=$NCPUS
MEM="$MEM"
QSUB_EXTRA_FLAGS="$QSUB_EXTRA_FLAGS"

END_TIME="$END_TIME"
END_DAYS=$END_DAYS
MAX_WALL_SECONDS=$MAX_WALL_SECONDS

SCRIPT="$SCRIPT_DEST"
DEBUG=$DEBUG
# ===== end config =====
EOF
echo "Wrote config: $CONFIG_FILE"

# ---------- write PBS job script ----------
cat > "$SCRIPT_DEST" <<'PBSEOF'
#!/usr/bin/env bash
set -euo pipefail

# Load config (export variables)
CONFIG="${CONFIG:-$HOME/.config/pbs-vscode-tunnel/config.env}"
if [[ -f "$CONFIG" ]]; then set -a; . "$CONFIG"; set +a; fi

# Ensure VS Code CLI is on PATH
export PATH="${CODE_CLI_DIR:-$HOME/.vscode_cli}:$PATH"

# Tunnel identity (unique per job)
# Safely handle cases where PBS_JOBID may be unset (e.g., during bootstrap)
JOBID_RAW="${PBS_JOBID-}"
JOB_SHORT="${JOBID_RAW%%.*}"
if [[ -z "${JOB_SHORT:-}" ]]; then
  JOB_SHORT="bootstrap-$(date +%s)-$$"
fi
RAW_NAME="$(hostname)_$JOB_SHORT"
SAFE_TUN_NAME=$(printf "%s" "$RAW_NAME" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9._-]+/-/g;s/^-+|-+$//g')

# Logging
LOG_DIR="${LOG_DIR:-$HOME/.vscode-tunnel/logs}"
mkdir -p "$LOG_DIR"
LOG_FILE="$LOG_DIR/$JOB_SHORT.log"

# Redirect stdout/stderr to the log file.
# This ensures all output from this script goes to the file pbs-tunnel is tailing.
exec >> "$LOG_FILE" 2>&1

# Prepend JobSpec info
{
  echo
  echo "========== PBS Tunnel JobSpec =========="
  echo "Submitted at : $(date -Is)"
  echo "JobID        : ${PBS_JOBID-unknown}"
  echo "Script       : $0"
  echo "NCPUS        : ${NCPUS:-n/a}"
  echo "MEM          : ${MEM:-n/a}"
  echo "WALLTIME     : ${PBS_WALLTIME:-n/a}"
  echo "Log file     : $LOG_FILE"
  echo "========================================"
  echo
  echo "[info] PBS job started, waiting for tunnel startup"
}

URL_FILE="$LOG_DIR/$JOB_SHORT.url"

# Per-job server identity (avoids machine collisions)
AGENT_PARENT="${AGENT_PARENT:-${TMPDIR:-/tmp}}"
export VSCODE_AGENT_FOLDER="$AGENT_PARENT/.vscode-server-${JOB_SHORT}"
mkdir -p "$VSCODE_AGENT_FOLDER"

# Extensions directory (reuse Remote-SSH if present)
EXT_DIR="${EXT_DIR:-$HOME/.vscode-server/extensions}"
if [[ ! -d "$EXT_DIR" ]]; then
  echo "[warn] $EXT_DIR not found, creating empty extensions dir"
  mkdir -p "$EXT_DIR"
fi

# CLI data dir (tokens/metadata)
export VSCODE_CLI_DATA_DIR="${VSCODE_CLI_DATA_DIR:-$HOME/.vscode/cli}"

cleanup() {
  echo "[cleanup] Unregistering tunnel '$SAFE_TUN_NAME'..."
  code tunnel unregister || true
}
trap cleanup EXIT INT TERM

URL="https://vscode.dev/tunnel/$SAFE_TUN_NAME"
echo "$URL" > "$URL_FILE"

{
  echo
  echo "========== VS Code Tunnel =========="
  echo "[info] $(date -Is) Host=$(hostname) Job=${PBS_JOBID-unknown}"
  echo "[info] Tunnel name: $SAFE_TUN_NAME"
  echo "[info] Connect via: $URL"
  echo "[info] Server data dir (per-job): $VSCODE_AGENT_FOLDER"
  echo "[info] Extensions dir (persistent): $EXT_DIR"
  echo "===================================="
  echo
}

# Always do device login (robust on HPC)
echo "[info] Starting device login flow (see code + URL below)"
code tunnel user login --provider github

# Start the tunnel
if command -v stdbuf >/dev/null 2>&1; then
  stdbuf -oL -eL code tunnel \
    --accept-server-license-terms \
    --name "$SAFE_TUN_NAME" \
    --server-data-dir "$VSCODE_AGENT_FOLDER" \
    --extensions-dir "$EXT_DIR" \
    --disable-telemetry
else
  code tunnel \
    --accept-server-license-terms \
    --name "$SAFE_TUN_NAME" \
    --server-data-dir "$VSCODE_AGENT_FOLDER" \
    --extensions-dir "$EXT_DIR" \
    --disable-telemetry
fi

PBSEOF
chmod +x "$SCRIPT_DEST"
echo "Wrote PBS script: $SCRIPT_DEST"

# ---------- write launcher ----------
cat > "$LAUNCHER_DEST" <<'LAUNCHEOF'
#!/usr/bin/env bash
set -euo pipefail

# Load config (export variables)
CONFIG="${CONFIG:-$HOME/.config/pbs-vscode-tunnel/config.env}"
if [[ -f "$CONFIG" ]]; then set -a; . "$CONFIG"; set +a; fi

# Defaults (env/config may have set these)
NCPUS="${NCPUS:-16}"
MEM="${MEM:-128gb}"
SCRIPT="${SCRIPT:-$HOME/.vscode-tunnel/vscode-tunnel.pbs}"
LOG_DIR="${LOG_DIR:-$HOME/.vscode-tunnel/logs}"
END_TIME="${END_TIME:-03:00}"
END_DAYS="${END_DAYS:-1}"
MAX_WALL_SECONDS="${MAX_WALL_SECONDS:-259200}"
QSUB_EXTRA_FLAGS="${QSUB_EXTRA_FLAGS:-}"
DEBUG="${DEBUG:-0}"

WALL=""
END_DATETIME=""

gnu_or_bsd_date() { if date -d "now" >/dev/null 2>&1; then echo gnu; else echo bsd; fi; }

compute_walltime() {
  local now target diff day flavour; flavour=$(gnu_or_bsd_date)
  now=$(date +%s)
  for ((day=1; day<=END_DAYS; day++)); do
    if [[ "$flavour" == gnu ]]; then
      target=$(date -d "today +$day day $END_TIME" +%s)
      END_DATETIME=$(date -d "@$target" "+%Y-%m-%d %H:%M")
    else
      target=$(date -j -v+"$day"d -f "%Y-%m-%d %H:%M" "$(date +%Y-%m-%d) $END_TIME" +%s)
      END_DATETIME=$(date -j -f "%s" "$target" "+%Y-%m-%d %H:%M")
    fi
    diff=$((target - now))
    if (( diff <= MAX_WALL_SECONDS )); then
      printf -v WALL "%02d:%02d:%02d" $((diff/3600)) $(((diff%3600)/60)) $((diff%60))
      return 0
    fi
  done
  local capped=$((now + MAX_WALL_SECONDS))
  if [[ "$flavour" == gnu ]]; then
    END_DATETIME=$(date -d "@$capped" "+%Y-%m-%d %H:%M")
  else
    END_DATETIME=$(date -j -f "%s" "$capped" "+%Y-%m-%d %H:%M")
  fi
  printf -v WALL "%02d:%02d:%02d" $((MAX_WALL_SECONDS/3600)) $(((MAX_WALL_SECONDS%3600)/60)) $((MAX_WALL_SECONDS%60))
}

# Flags
while [[ $# -gt 0 ]]; do
  case "$1" in
    --ncpus) NCPUS="$2"; shift 2 ;;
    --mem) MEM="$2"; shift 2 ;;
    --wall) WALL="$2"; END_DATETIME="(manual override)"; shift 2 ;;
    --end-time) END_TIME="$2"; shift 2 ;;
    --end-days) END_DAYS="$2"; shift 2 ;;
    --script) SCRIPT="$2"; shift 2 ;;
    --logdir) LOG_DIR="$2"; shift 2 ;;
    --debug) DEBUG=1; shift ;;
    -h|--help)
      cat <<USAGE
Usage: pbs-tunnel [options]
  --ncpus N            CPUs per job (default from config/env)
  --mem SIZE           Memory (e.g. 32gb)
  --wall HH:MM:SS      Explicit walltime (overrides end-time logic)
  --end-time HH:MM     Target cutoff time (default ${END_TIME})
  --end-days N         Choose cutoff up to N days ahead (default ${END_DAYS})
  --script FILE        Path to PBS job script
  --logdir DIR         Where logs live
  --debug              Let PBS write .o/.e files (default: discard via /dev/null)
  -h, --help           Show this help
Notes: Defaults & directories are controlled by \$HOME/.config/pbs-vscode-tunnel/config.env
USAGE
      exit 0 ;;
    *) echo "Unknown option: $1" >&2; exit 1 ;;
  esac
done

mkdir -p "$LOG_DIR"

# Compute walltime unless explicitly set
if [[ -z "${WALL:-}" ]]; then compute_walltime; fi

# Build qsub args
QSUB_ARGS=(-N "vscode_tunnel" -l "select=1:ncpus=${NCPUS}:mem=${MEM}" -l "walltime=${WALL}")

# By default, suppress .o/.e; in --debug mode, let PBS create/join them
if [[ "$DEBUG" -eq 0 ]]; then
  QSUB_ARGS+=(-o /dev/null -e /dev/null)
else
  QSUB_ARGS+=(-o "${LOG_DIR}/debug.out" -e "${LOG_DIR}/debug.err")
fi

# shellcheck disable=SC2206
[[ -n "$QSUB_EXTRA_FLAGS" ]] && QSUB_ARGS+=($QSUB_EXTRA_FLAGS)

JOBID=$(qsub "${QSUB_ARGS[@]}" "$SCRIPT")
JOB_SHORT="${JOBID%%.*}"
LOG_FILE="$LOG_DIR/$JOB_SHORT.log"

# Wait for the job to create the log, then tail it.
echo "[info] Job submitted: $JOBID"
echo "[info] Waiting for log file to appear at: $LOG_FILE"
while [[ ! -f "$LOG_FILE" ]]; do sleep 1; done

echo "[info] Tailing live log..."
tail -n+1 -F "$LOG_FILE" &
TAILPID=$!

# Stop tail when job finishes
while qstat "$JOBID" >/dev/null 2>&1; do sleep 5; done
echo "[info] Job $JOBID finished; closing log."
kill $TAILPID 2>/dev/null || true
wait $TAILPID 2>/dev/null || true
LAUNCHEOF
chmod +x "$LAUNCHER_DEST"
echo "Wrote launcher: $LAUNCHER_DEST"

# ---------- PATH & CLI handling ----------
if ! grep -qE "(^|:)$BIN_DIR(:|$)" <<< "${PATH}"; then
  if ask_yn "Add 'export PATH=\"$BIN_DIR:\$PATH\"' to ~/.bashrc?" y; then
    echo "export PATH=\"$BIN_DIR:\$PATH\"" >> "$HOME/.bashrc"
    echo "Added to ~/.bashrc (new shell to use 'pbs-tunnel')."
  else
    echo "Skipping PATH update."
  fi
fi

if ! require_cmd code; then
  echo "'code' CLI not found on PATH."
  if ask_yn "Download & install VS Code CLI to $CODE_CLI_DIR?" y; then
    mkdir -p "$CODE_CLI_DIR"
    tmp=$(mktemp -d)
    if command -v curl >/devnull 2>&1; then
      curl -fsSL "https://code.visualstudio.com/sha/download?build=stable&os=cli-linux-x64" -o "$tmp/vscode_cli.tar.gz"
    elif command -v wget >/dev/null 2>&1; then
      wget -qO "$tmp/vscode_cli.tar.gz" "https://code.visualstudio.com/sha/download?build=stable&os=cli-linux-x64"
    else
      echo "Need curl or wget to fetch the CLI. Aborting CLI install."; exit 1
    fi
    tar -xzf "$tmp/vscode_cli.tar.gz" -C "$CODE_CLI_DIR"
    rm -rf "$tmp"
    echo "CLI installed under $CODE_CLI_DIR"
    if ! grep -qE "(^|:)$CODE_CLI_DIR(:|$)" <<< "${PATH}"; then
      if ask_yn "Add 'export PATH=\"$CODE_CLI_DIR:\$PATH\"' to ~/.bashrc?" y; then
        echo "export PATH=\"$CODE_CLI_DIR:\$PATH\"" >> "$HOME/.bashrc"
        echo "Added CLI dir to PATH in ~/.bashrc."
      else
        echo "Remember to add CLI dir to PATH yourself."
      fi
    fi
  else
    echo "Skipping CLI download. Ensure 'code' is on PATH before using pbs-tunnel."
  fi
fi

echo
echo "=== Install complete ==="
echo "Config file : $CONFIG_FILE"
echo "PBS script  : $SCRIPT_DEST"
echo "Launcher    : $LAUNCHER_DEST"
echo
echo "Usage:"
echo "  pbs-tunnel                 # use defaults from config"
echo "  pbs-tunnel --ncpus 8 --mem 32gb --end-time 02:00 --end-days 2"
echo "  pbs-tunnel --debug         # keep PBS .o/.e files"
