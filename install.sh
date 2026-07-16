#!/usr/bin/env bash
set -euo pipefail

# pbs-vscode-tunnel interactive installer.
# Copies bin/pbs-tunnel and pbs/vscode-tunnel.pbs into place and writes a
# config.env from your answers. Nothing is written until you confirm.

SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LAUNCHER_SRC="$SRC_DIR/bin/pbs-tunnel"
PBS_SRC="$SRC_DIR/pbs/vscode-tunnel.pbs"

# ---------- style ----------
if [[ -t 1 && -t 2 ]] && command -v tput >/dev/null 2>&1 && (( $(tput colors 2>/dev/null || echo 0) >= 8 )); then
  BOLD=$(tput bold); DIM=$(tput dim); RESET=$(tput sgr0)
  CYAN=$(tput setaf 6); GREEN=$(tput setaf 2); RED=$(tput setaf 1)
else
  BOLD=""; DIM=""; RESET=""; CYAN=""; GREEN=""; RED=""
fi

say()  { printf '%s\n' "$*"; }
ok()   { printf '  %s %s\n' "${GREEN}✓${RESET}" "$*"; }
fail() { printf '  %s %s\n' "${RED}✗${RESET}" "$*" >&2; }
note() { printf '  %s%s%s\n' "$DIM" "$*" "$RESET"; }

rule() { local n=$1 s=""; while (( n-- > 0 )); do s+="─"; done; printf '%s' "$s"; }
section() {
  local title="$1" tail_len=$(( 44 - ${#1} ))
  (( tail_len < 2 )) && tail_len=2
  printf '\n%s──%s %s%s%s %s%s%s\n\n' \
    "$CYAN" "$RESET" "$BOLD" "$title" "$RESET" "$CYAN" "$(rule "$tail_len")" "$RESET"
}

# ---------- helpers ----------
expand_tilde() { local p="$1"; printf '%s' "${p/#\~/$HOME}"; }
ask() { # ask "Prompt" "default"
  local p="$1" d="${2-}" r
  if [[ -n "$d" ]]; then
    read -r -p "  ${BOLD}${p}${RESET} ${DIM}[${d}]${RESET}: " r || true
    r="${r:-$d}"
  else
    read -r -p "  ${BOLD}${p}${RESET}: " r || true
  fi
  expand_tilde "$r"
}
ask_yn() { # ask_yn "Prompt" "y|n"
  local p="$1" def="${2:-y}" r show
  show=$( [[ "$def" == y ]] && echo "Y/n" || echo "y/N" )
  read -r -p "  ${BOLD}${p}${RESET} ${DIM}[${show}]${RESET}: " r || true
  r="${r:-$def}"
  [[ "${r,,}" =~ ^y(es)?$ ]]
}
valid_hhmm() { [[ "$1" =~ ^([01]?[0-9]|2[0-3]):[0-5][0-9]$ ]]; }
valid_int() { [[ "$1" =~ ^[0-9]+$ ]]; }
valid_tunnel_name() { [[ "$1" =~ ^[a-zA-Z0-9-]{1,20}$ ]]; }
path_contains() { case ":$PATH:" in *":$1:"*) return 0 ;; *) return 1 ;; esac; }

[[ -f "$LAUNCHER_SRC" ]] || { fail "Missing $LAUNCHER_SRC — run from a full checkout."; exit 1; }
[[ -f "$PBS_SRC" ]] || { fail "Missing $PBS_SRC — run from a full checkout."; exit 1; }

# ---------- banner ----------
say ""
say "  ${CYAN}╭─────────────────────────────────────────────╮${RESET}"
say "  ${CYAN}│${RESET}  ${BOLD}pbs-vscode-tunnel${RESET} ${DIM}· interactive installer${RESET}  ${CYAN}│${RESET}"
say "  ${CYAN}╰─────────────────────────────────────────────╯${RESET}"
note "VS Code Remote Tunnels inside PBS jobs. Answers in [brackets] are"
note "defaults — press Enter to accept. Nothing is written until you confirm."

# ---------- gather answers (no writes yet) ----------
section "Paths"
BIN_DIR=$(ask "Install directory for the 'pbs-tunnel' executable" "$HOME/.local/bin")
CONFIG_DIR=$(ask "Config directory" "$HOME/.config/pbs-vscode-tunnel")
BASE_DIR=$(ask "Base working directory (PBS script + state)" "$HOME/.vscode-tunnel")
LOG_DIR=$(ask "Log directory" "$BASE_DIR/logs")
CODE_CLI_DIR=$(ask "Directory for VS Code CLI ('code' binary)" "$HOME/.vscode_cli")
VSCODE_CLI_DATA_DIR=$(ask "CLI data directory (auth token + tunnel registration)" "$HOME/.vscode/cli")
SERVER_DATA_DIR=$(ask "Persistent server data directory (settings, workspace state)" "$BASE_DIR/server-data")

if [[ -d "$HOME/.vscode-server/extensions" ]]; then
  EXT_DIR_DEF="$HOME/.vscode-server/extensions"
elif [[ -d "$HOME/.vscode-server-insiders/extensions" ]]; then
  EXT_DIR_DEF="$HOME/.vscode-server-insiders/extensions"
else
  EXT_DIR_DEF="$BASE_DIR/extensions"
fi
EXT_DIR=$(ask "Extensions directory (shared/persistent)" "$EXT_DIR_DEF")

section "Tunnel"
TUNNEL_NAME=$(ask "Tunnel name (max 20 chars, letters/digits/hyphens)" "vscode-tunnel")
valid_tunnel_name "$TUNNEL_NAME" || { fail "Invalid tunnel name (max 20 chars, [a-zA-Z0-9-] only)"; exit 1; }

section "PBS defaults"
NCPUS=$(ask "Default CPUs per job" "16")
valid_int "$NCPUS" || { fail "Invalid integer for CPUs"; exit 1; }
MEM=$(ask "Default memory per job (e.g. 32gb, 128gb)" "128gb")
QSUB_EXTRA_FLAGS=$(ask "Extra qsub flags (space-separated or blank)" "")

section "Walltime"
END_TIME=$(ask "Target end-time (HH:MM)" "03:00")
valid_hhmm "$END_TIME" || { fail "Invalid HH:MM"; exit 1; }
END_DAYS=$(ask "Consider end-time up to N days ahead" "1")
valid_int "$END_DAYS" || { fail "Invalid integer for days"; exit 1; }
MAX_WALL_SECONDS=$(ask "Max walltime seconds cap (72h=259200)" "259200")
valid_int "$MAX_WALL_SECONDS" || { fail "Invalid integer seconds"; exit 1; }

section "Other"
ask_yn "Enable DEBUG by default (keep PBS .o/.e files)?" n && DEBUG=1 || DEBUG=0

SCRIPT_DEST="$BASE_DIR/vscode-tunnel.pbs"
LAUNCHER_DEST="$BIN_DIR/pbs-tunnel"
CONFIG_FILE="$CONFIG_DIR/config.env"

# ---------- confirm ----------
section "Summary"
printf '  %s%-14s%s %s\n' "$DIM" "Launcher"    "$RESET" "$LAUNCHER_DEST"
printf '  %s%-14s%s %s\n' "$DIM" "PBS script"  "$RESET" "$SCRIPT_DEST"
printf '  %s%-14s%s %s\n' "$DIM" "Config file" "$RESET" "$CONFIG_FILE"
printf '  %s%-14s%s %s\n' "$DIM" "Logs"        "$RESET" "$LOG_DIR"
printf '  %s%-14s%s %s\n' "$DIM" "Server data" "$RESET" "$SERVER_DATA_DIR"
printf '  %s%-14s%s %s\n' "$DIM" "Extensions"  "$RESET" "$EXT_DIR"
printf '  %s%-14s%s %s\n' "$DIM" "Tunnel name" "$RESET" "$TUNNEL_NAME"
printf '  %s%-14s%s ncpus=%s mem=%s end=%s (+%sd, cap %ss)\n' \
  "$DIM" "Job defaults" "$RESET" "$NCPUS" "$MEM" "$END_TIME" "$END_DAYS" "$MAX_WALL_SECONDS"
say ""
ask_yn "Proceed?" y || { note "Aborted; nothing written."; exit 1; }

# ---------- write ----------
section "Installing"
mkdir -p "$BIN_DIR" "$CONFIG_DIR" "$BASE_DIR" "$LOG_DIR" "$SERVER_DATA_DIR" "$EXT_DIR"

cat > "$CONFIG_FILE" <<EOF
# ===== pbs-vscode-tunnel config (generated $(date -Is)) =====
BASE_DIR="$BASE_DIR"
LOG_DIR="$LOG_DIR"
CODE_CLI_DIR="$CODE_CLI_DIR"
VSCODE_CLI_DATA_DIR="$VSCODE_CLI_DATA_DIR"
SERVER_DATA_DIR="$SERVER_DATA_DIR"
EXT_DIR="$EXT_DIR"

TUNNEL_NAME="$TUNNEL_NAME"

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
ok "Config      $CONFIG_FILE"

install -m 0755 "$PBS_SRC" "$SCRIPT_DEST"
ok "PBS script  $SCRIPT_DEST"

install -m 0755 "$LAUNCHER_SRC" "$LAUNCHER_DEST"
ok "Launcher    $LAUNCHER_DEST"

# ---------- PATH & CLI handling ----------
if ! path_contains "$BIN_DIR"; then
  say ""
  note "$BIN_DIR is not on your PATH."
  if ask_yn "Add 'export PATH=\"$BIN_DIR:\$PATH\"' to ~/.bashrc?" y; then
    echo "export PATH=\"$BIN_DIR:\$PATH\"" >> "$HOME/.bashrc"
    ok "Added to ~/.bashrc (open a new shell to use 'pbs-tunnel')"
  else
    note "Skipping PATH update."
  fi
fi

if ! command -v code >/dev/null 2>&1 && [[ ! -x "$CODE_CLI_DIR/code" ]]; then
  say ""
  note "'code' CLI not found on PATH or in $CODE_CLI_DIR."
  if ask_yn "Download & install VS Code CLI to $CODE_CLI_DIR?" y; then
    mkdir -p "$CODE_CLI_DIR"
    tmp=$(mktemp -d)
    CLI_URL="https://code.visualstudio.com/sha/download?build=stable&os=cli-linux-x64"
    if command -v curl >/dev/null 2>&1; then
      if [[ -n "$BOLD" ]]; then
        curl -fL --progress-bar "$CLI_URL" -o "$tmp/vscode_cli.tar.gz"
      else
        curl -fsSL "$CLI_URL" -o "$tmp/vscode_cli.tar.gz"
      fi
    elif command -v wget >/dev/null 2>&1; then
      wget -qO "$tmp/vscode_cli.tar.gz" "$CLI_URL"
    else
      fail "Need curl or wget to fetch the CLI. Aborting CLI install."
      rm -rf "$tmp"
      exit 1
    fi
    tar -xzf "$tmp/vscode_cli.tar.gz" -C "$CODE_CLI_DIR"
    rm -rf "$tmp"
    ok "CLI installed under $CODE_CLI_DIR"
    if ! path_contains "$CODE_CLI_DIR"; then
      if ask_yn "Add 'export PATH=\"$CODE_CLI_DIR:\$PATH\"' to ~/.bashrc?" y; then
        echo "export PATH=\"$CODE_CLI_DIR:\$PATH\"" >> "$HOME/.bashrc"
        ok "Added CLI dir to PATH in ~/.bashrc"
      else
        note "The PBS job adds \$CODE_CLI_DIR to PATH itself, so this is optional."
      fi
    fi
  else
    note "Skipping CLI download. Ensure 'code' is available at $CODE_CLI_DIR/code or on PATH."
  fi
fi

# ---------- done ----------
section "Install complete"
say "  ${BOLD}Try it:${RESET}"
say "    pbs-tunnel                 ${DIM}# use defaults from config${RESET}"
say "    pbs-tunnel --ncpus 8 --mem 32gb --end-time 02:00 --end-days 2"
say "    pbs-tunnel --name second   ${DIM}# concurrent tunnel under another name${RESET}"
say "    pbs-tunnel --debug         ${DIM}# keep PBS .o/.e files${RESET}"
say ""
