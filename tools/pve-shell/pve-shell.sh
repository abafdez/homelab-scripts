#!/usr/bin/env bash

# Copyright (c) 2026 abafdez
# Author: abafdez
# License: MIT | https://github.com/abafdez/homelab-scripts/raw/main/LICENSE

# =============================================================================
# pve-shell: shell quality-of-life for a Proxmox VE host and its containers.
# Runs ON THE PROXMOX HOST, as root. Standalone: it doesn't use the
# community-scripts engine (like upstream's tools/pve/*.sh host tools).
#
# What it does right now: a coloured prompt that shows WHERE you are, so a
# shell on the host never looks like a shell in a container:
#
#    HOST pve1   root:/etc/pve#      red: the Proxmox host itself, careful
#    CT docker   root:/opt#          green: inside an LXC container
#    VM ubuntu   root:~#             yellow: inside a VM
#    WSL laptop  user:~$             blue: WSL on your PC
#
# The terminal window/tab title shows the same, e.g. "[HOST] pve1".
#
# How: one self-contained prompt file, /etc/profile.d/zz-homelab-prompt.sh,
# that works out at every shell start which of the four it's in. The same
# file is installed on the host and pushed into the containers you pick, plus
# one marked line at the end of root's ~/.bashrc so non-login shells (like
# `pct enter`) get it too. Running the tool again is safe: it rewrites the
# file and never adds the line twice. `uninstall` removes both again.
#
# Usage (see docs/pve-shell.md):
#   pve-shell.sh [install|uninstall] [--cts all|none|<id>,<id>...]
#     no --cts and a terminal: a checklist of running containers (all ticked)
#     no --cts and no terminal: host only
# =============================================================================

set -Eeuo pipefail   # stop on errors, unset variables and failed pipes

VERSION="0.1.0"

# --- Fixed paths ------------------------------------------------------------------
# PROMPT_FILE: /etc/profile.d/ is read by login shells (SSH, the PVE web
# console, `su -`) on Debian, Ubuntu and Alpine alike. "zz-" makes it run last
# there, after anything else that sets a prompt.
PROMPT_FILE=/etc/profile.d/zz-homelab-prompt.sh
# The marker identifies our line in ~/.bashrc, so we can find it and remove it.
MARK="# homelab-scripts: pve-shell prompt"
# ~/.bashrc is read by interactive non-login bash shells (`pct enter`, a new
# tmux pane, typing `bash`). Appended at the END so it wins over any PS1 that
# a distro's own .bashrc sets earlier (Ubuntu's does).
BASHRC_LINE="[ -r $PROMPT_FILE ] && . $PROMPT_FILE  $MARK"
ROOT_BASHRC=/root/.bashrc

# --- Output helpers -----------------------------------------------------------------
# Colours only on a terminal. msg_warn/msg_error go to stderr.
if [[ -t 1 ]]; then
  RD=$'\e[01;31m' YW=$'\e[33m' GN=$'\e[1;92m' BL=$'\e[36m' CL=$'\e[0m'
else
  RD="" YW="" GN="" BL="" CL=""
fi
msg_info()  { printf ' %s•%s %s\n' "$BL" "$CL" "$*"; }
msg_ok()    { printf ' %s✓%s %s\n' "$GN" "$CL" "$*"; }
msg_warn()  { printf ' %s!%s %s\n' "$YW" "$CL" "$*" >&2; }
msg_error() { printf ' %s✗%s %s\n' "$RD" "$CL" "$*" >&2; }
die()       { msg_error "$*"; exit 1; }

# --- The prompt file ------------------------------------------------------------------
# Printed here, saved to a temp file, then installed on the host and pushed
# into containers. It's POSIX sh, not bash, so Alpine's ash can read it too.
# The quoted 'EOF' means nothing in it is expanded now: it runs later, in
# whatever shell sources it.
prompt_file_content() {
  cat <<'EOF'
# Installed by homelab-scripts pve-shell (tools/pve-shell/pve-shell.sh).
# Managed file: re-running pve-shell overwrites it, `pve-shell.sh uninstall` removes it.
# Coloured prompt showing where you are: HOST (red), CT (green), VM (yellow), WSL (blue).

# Interactive shells only: scripts and `pct exec` commands are left alone.
case $- in *i*) ;; *) return 0 ;; esac

# Where am I? First match wins:
#   pveversion exists              -> the Proxmox host (also a nested test PVE)
#   kernel says "microsoft"        -> WSL
#   systemd's container marker, or
#   PID 1 has container=... set    -> an LXC container (the second also covers Alpine/no systemd)
#   systemd-detect-virt says VM    -> a VM
#   none of these                  -> bare metal, treated like a host: red
if command -v pveversion >/dev/null 2>&1; then
  _hl_tag=HOST _hl_c='97;41'
elif grep -qi microsoft /proc/sys/kernel/osrelease 2>/dev/null; then
  _hl_tag=WSL _hl_c='30;44'
elif [ -f /run/systemd/container ] || grep -qa 'container=' /proc/1/environ 2>/dev/null; then
  _hl_tag=CT _hl_c='30;42'
elif command -v systemd-detect-virt >/dev/null 2>&1 && systemd-detect-virt -q --vm; then
  _hl_tag=VM _hl_c='30;43'
else
  _hl_tag=HOST _hl_c='97;41'
fi

# Literal ESC and BEL characters (ash doesn't understand \e in PS1).
_hl_e=$(printf '\033')
_hl_bel=$(printf '\007')

# Terminal window/tab title "[HOST] pve1", for terminals that support it.
# \[ \] mark non-printing parts so line editing counts the width right.
case ${TERM:-} in
  xterm* | screen* | tmux* | alacritty | foot* | wezterm) _hl_title="\[${_hl_e}]0;[${_hl_tag}] \h${_hl_bel}\]" ;;
  *) _hl_title="" ;;
esac

# The prompt: [ TAG host ] in colour, then user:path in bold blue, then # for root / $ for others.
#   \h host name   \u user   \w current folder   \$ "#" when root, "$" otherwise
PS1="${_hl_title}\[${_hl_e}[1;${_hl_c}m\] ${_hl_tag} \h \[${_hl_e}[0m\] \u:\[${_hl_e}[1;34m\]\w\[${_hl_e}[0m\]\\$ "

unset _hl_tag _hl_c _hl_e _hl_bel _hl_title
EOF
}

# --- Shell snippets that edit ~/.bashrc ------------------------------------------------
# Plain sh, so the same code runs on the host and inside any container (via
# pct exec, where bash may not even exist). Arguments: $1 marker, $2 line,
# $3 rc file. Passed as arguments rather than pasted into the code, so no
# quoting can break.
#
# ADD: only where bash is installed; creates the file if missing; appends the
# line only if the marker isn't there yet (so re-runs change nothing). If the
# file doesn't end with a newline, one is added first so our line stays separate
# ($(tail -c1) of a file ending in a newline is empty, because $(...) strips it).
ADD_SNIPPET='command -v bash >/dev/null 2>&1 || exit 0
touch "$3"
grep -qF "$1" "$3" && exit 0
[ -s "$3" ] && [ -n "$(tail -c1 "$3")" ] && echo >>"$3"
printf "%s\n" "$2" >>"$3"'
# REMOVE: drop every line containing the marker. `cat >` writes back into the
# same file, so its owner and permissions stay as they were.
REMOVE_SNIPPET='[ -f "$3" ] && grep -qF "$1" "$3" || exit 0
grep -vF "$1" "$3" >"$3.pve-shell.tmp" || true
cat "$3.pve-shell.tmp" >"$3"
rm -f "$3.pve-shell.tmp"'

# --- Host ------------------------------------------------------------------------------------
install_host() {   # install_host TMPFILE
  install -m 0644 "$1" "$PROMPT_FILE"
  sh -c "$ADD_SNIPPET" sh "$MARK" "$BASHRC_LINE" "$ROOT_BASHRC"
  msg_ok "Host $(hostname -s): prompt installed"
}

uninstall_host() {
  rm -f "$PROMPT_FILE"
  sh -c "$REMOVE_SNIPPET" sh "$MARK" "$BASHRC_LINE" "$ROOT_BASHRC"
  msg_ok "Host $(hostname -s): prompt removed"
}

# --- Containers ----------------------------------------------------------------------------
# ct_name ID: the container's hostname from its config (for menus and messages).
ct_name() { pct config "$1" 2>/dev/null | awk '/^hostname:/ {print $2}'; }
# Templates can't run, so they're never offered.
ct_is_template() { pct config "$1" 2>/dev/null | grep -q '^template: 1'; }
ct_is_running() { [[ $(pct status "$1" 2>/dev/null) == "status: running" ]]; }

# install_ct ID TMPFILE: copy the prompt file in (pct push needs the CT
# running), then run the ADD snippet inside it. Failures are reported per
# container and don't stop the others.
install_ct() {
  local id=$1 tmp=$2
  if pct push "$id" "$tmp" "$PROMPT_FILE" --perms 0644 </dev/null &&
    pct exec "$id" -- sh -c "$ADD_SNIPPET" sh "$MARK" "$BASHRC_LINE" "$ROOT_BASHRC" </dev/null; then
    msg_ok "CT $id ($(ct_name "$id")): prompt installed"
  else
    msg_warn "CT $id ($(ct_name "$id")): failed, skipped"
    return 1
  fi
}

uninstall_ct() {
  local id=$1
  if pct exec "$id" -- sh -c "rm -f '$PROMPT_FILE'; $REMOVE_SNIPPET" sh "$MARK" "$BASHRC_LINE" "$ROOT_BASHRC" </dev/null; then
    msg_ok "CT $id ($(ct_name "$id")): prompt removed"
  else
    msg_warn "CT $id ($(ct_name "$id")): failed, skipped"
    return 1
  fi
}

# --- Which containers ------------------------------------------------------------------------
# Fills the global CTS array from --cts, or from a whiptail checklist.
# Only running, non-template containers can be changed; stopped ones are
# listed so you know to run the tool again after starting them.
CTS=()
TMP=""
choose_cts() {   # choose_cts SPEC   (SPEC: all | none | 101,102 | "" = ask)
  local spec=$1 id running=() stopped=()
  # pct list: header line, then one row per CT; the first column is the ID.
  for id in $(pct list 2>/dev/null | awk 'NR>1 {print $1}'); do
    ct_is_template "$id" && continue
    if ct_is_running "$id"; then running+=("$id"); else stopped+=("$id"); fi
  done
  if ((${#stopped[@]} > 0)); then
    msg_info "Stopped containers skipped (start them and run again): ${stopped[*]}"
  fi

  case $spec in
    none) return 0 ;;
    all) CTS=("${running[@]}"); return 0 ;;
    "") ;;   # ask below
    *)
      # An explicit list: each ID must be a running, non-template container.
      local IFS=,
      for id in $spec; do
        [[ $id =~ ^[0-9]+$ ]] || die "Not a container ID: $id"
        [[ " ${running[*]} " == *" $id "* ]] || die "CT $id isn't a running container"
        CTS+=("$id")
      done
      return 0
      ;;
  esac

  # No --cts: ask with a checklist if we can, otherwise host only.
  ((${#running[@]} > 0)) || return 0
  if [[ ! -t 0 ]] || ! command -v whiptail >/dev/null 2>&1; then
    msg_info "No terminal: host only. Use --cts all or --cts <id>,<id> for containers."
    return 0
  fi
  local items=() picked
  for id in "${running[@]}"; do items+=("$id" "$(ct_name "$id")" ON); done
  # whiptail draws on the terminal and prints the choice on stderr; the 3>&1
  # 1>&2 2>&3 swap captures that choice. Cancel = no containers.
  picked=$(whiptail --backtitle "homelab-scripts pve-shell" --title "Containers" \
    --checklist "\nAlso apply to these running containers:\n(space toggles, Enter confirms)" \
    20 60 10 "${items[@]}" 3>&1 1>&2 2>&3) || { msg_info "No containers selected."; return 0; }
  # whiptail returns "101" "102": strip the quotes.
  read -r -a CTS <<<"${picked//\"/}"
}

# --- Main ------------------------------------------------------------------------------------
usage() {
  cat <<EOF
pve-shell $VERSION: coloured "where am I" prompt for a Proxmox host and its containers

Usage: pve-shell.sh [install|uninstall] [--cts all|none|<id>,<id>...]
  install     (default) prompt on this host, and in the containers you pick
  uninstall   remove it again from this host and the containers you pick
  --cts       which running containers; without it you get a checklist
              (or host only when there is no terminal)
EOF
}

main() {
  local action=install cts_spec="" asked_cts=0
  while (($# > 0)); do
    case $1 in
      install | uninstall) action=$1 ;;
      --cts) [[ $# -ge 2 ]] || die "--cts needs a value: all, none or <id>,<id>"; cts_spec=$2; asked_cts=1; shift ;;
      --cts=*) cts_spec=${1#--cts=}; asked_cts=1 ;;
      -h | --help | help) usage; exit 0 ;;
      *) usage; die "Unknown argument: $1" ;;
    esac
    shift
  done
  ((asked_cts == 0 || ${#cts_spec} > 0)) || die "--cts needs a value: all, none or <id>,<id>"

  [[ $EUID -eq 0 ]] || die "Run this as root on the Proxmox host."
  command -v pveversion >/dev/null 2>&1 || die "This isn't a Proxmox VE host (pveversion not found)."

  choose_cts "$cts_spec"

  local id failed=0
  if [[ $action == install ]]; then
    # TMP is global so the EXIT trap can still see it after main returns.
    TMP=$(mktemp)
    trap 'rm -f "$TMP"' EXIT
    prompt_file_content >"$TMP"
    install_host "$TMP"
    for id in "${CTS[@]}"; do install_ct "$id" "$TMP" || failed=1; done
    msg_info "Open a new shell (or run: . $PROMPT_FILE) to see it."
  else
    uninstall_host
    for id in "${CTS[@]}"; do uninstall_ct "$id" || failed=1; done
    msg_info "This shell keeps its prompt until you open a new one (or run: exec bash -l)."
  fi
  ((failed == 0)) || die "Some containers failed (see above). Fix them and run again: it's safe to repeat."
}

main "$@"
