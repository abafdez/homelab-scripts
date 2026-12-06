#!/usr/bin/env bash

# Copyright (c) 2026 abafdez
# Author: abafdez
# License: MIT | https://github.com/abafdez/homelab-scripts/raw/main/LICENSE
# Source: https://desec.io | API: https://desec.readthedocs.io/en/latest/auth/tokens.html

# =============================================================================
# desec-token: inspect, configure and TEST the permissions of a deSEC API token.
#
# Runs anywhere with bash 4.4+, curl and jq. No root needed. Standalone (no
# community-scripts engine, its own msg_* helpers).
#
# Why: a fresh deSEC token can write EVERY record in EVERY domain of the
# account. deSEC can narrow that down with "RRset policies", but the web
# interface makes it fiddly, and a mistake (like forgetting the deny-by-default
# policy) leaves a token wide open without any visible sign. This tool sets
# exactly the policies and settings you ask for, then proves them with a live
# test using the token's own secret.
#
# deSEC's model (https://desec.readthedocs.io/en/latest/auth/tokens.html):
#   Token settings
#     allowed_subnets      IPs/subnets the token may be used from (default: any)
#     max_age              expires this long after creation (null = never)
#     max_unused_period    expires after this long unused (null = never)
#     perm_create_domain   may create domains          } policies do NOT limit
#     perm_delete_domain   may delete domains          } these flags
#     perm_manage_tokens   may manage ALL tokens, including removing its own
#                          policies: a scoped token must never have it
#     auto_policy          domains it creates get a write policy automatically
#   RRset policies: (domain, subname, type) -> perm_write
#     - a token with NO policies may write everything
#     - null in a field means "any"; the most specific match decides, in this
#       order: (d,s,t) (d,s,*) (d,*,t) (d,*,*) (*,s,t) (*,s,*) (*,*,t) (*,*,*)
#     - the DEFAULT policy is (*,*,*): it must exist before any other
#     - wildcard records ("*.app") are matched literally, not expanded
#     - policies only limit writes: every token can read every record
#
# How you describe what a token may write (all repeatable, mixable):
#   --allow DOMAIN[/SUBNAME[/TYPE]]   write permission; "*" = any, "@" = apex
#   --deny  DOMAIN[/SUBNAME[/TYPE]]   an explicit "no" inside a wider allow
#   --acme NAME                       shortcut: TXT _acme-challenge.<NAME>
#   --dyndns NAME                     shortcut: A and AAAA at NAME
#   --default deny|allow              the (*,*,*) policy (default: deny)
# With a terminal and no rules, a menu asks instead. It shows the complete
# list that will be applied (for an existing token, starting from its current
# policies), offers names to tick for ACME and dynDNS, and removes what you
# untick (see menu_rules).
#
# Steps (each a function below, called from main):
#   1. step_admin    the ADMIN token (perm_manage_tokens), hidden input, checked
#   2. step_domains  the account's domains (rules are checked against them)
#   3. find_token    finds the token by name (or plans to create it); --show
#                    stops here after printing everything about it
#   4. step_rules    turns --allow/--deny/--acme/--dyndns (or the menu) into
#                    policies
#   5. apply_token   creates the token or fixes its settings
#      step_policies default policy, the rules, and --prune of the rest
#   6. step_test     with the token's OWN secret: every policy is tried on a
#                    harmless test record and must behave as computed
#      finish        hands over a new secret once; optional --revoke-admin
#
# Safe to run again at any time: everything is "make it so", and a second run
# with the same arguments changes nothing.
#
# deSEC's rate limits (https://desec.readthedocs.io/en/latest/rate-limits.html),
# and how we stay inside them:
#   - token/policy management: 50/min, 600/h; DNS reads: 10/s, 50/min
#     (the menu lists existing names with one read per domain, at most 10);
#     RRset writes: 2/s, 15/min, 100/h, 300/day PER DOMAIN; 2000/day overall
#   - the test writes in BULK (one request creates all test records of a
#     domain, one deletes them), and every write is paced to stay below 2/s
#   - a 429 answer is honoured: we wait as long as its Retry-After says (up to
#     5 minutes, then stop and tell you how long to wait; a rerun continues
#     where it stopped, because everything is idempotent)
#
# Secrets:
#   - never on a command line (`ps` can't see them): curl reads the
#     Authorization header from a pipe (-K <(...)), see http()
#   - never on disk, except the API answers in a private temp dir (0700,
#     deleted on exit), and --secret-file if you ask for it
#   - a new token's secret goes to the TERMINAL (/dev/tty), not stdout, so a
#     `| tee log` doesn't catch it
#
# How it asks (only with a terminal; without one, everything comes from
# options and environment, and it never waits for input):
#   - whiptail installed: full-screen dialogs, the community-scripts look
#   - no whiptail, or --plain: the same questions as plain line prompts
#   - progress is always coloured lines, with a spinner while deSEC answers
# All of it goes through the ui_* functions and spin_start/spin_stop.
#
# Usage: see usage() below or docs/desec-token.md.
# =============================================================================

set -euo pipefail   # stop on errors, unset variables and failed pipes
# (No `set -E`/ERR trap: http() runs inside $(...), and a die there must just
# end that subshell, which then fails the assignment and stops us.)

VERSION="2.0.0"

# deSEC's API base URL. Only changed for testing (test/run.sh points it at the
# mock server). Trailing slash removed so "$API/path" never has "//".
API=${DESEC_API:-https://desec.io/api/v1}
API=${API%/}

# --- Output helpers ---------------------------------------------------------------
# Colours only on a terminal, and never when NO_COLOR is set (no-color.org).
# Progress goes to stdout, warnings and errors to stderr. die() printing to
# stderr matters: http() runs inside $(...), and an error printed to stdout
# there would be swallowed into the variable instead of shown.
if [[ -t 1 && -z ${NO_COLOR:-} ]]; then
  RD=$'\e[01;31m' YW=$'\e[33m' GN=$'\e[1;92m' BL=$'\e[36m' BD=$'\e[1m' DM=$'\e[2m' CL=$'\e[0m'
else
  RD="" YW="" GN="" BL="" BD="" DM="" CL=""
fi
# Every message first stops a running spinner (see spin_start), so the two
# never write over each other.
msg_info()  { spin_stop; printf ' %s•%s %s\n' "$BL" "$CL" "$*"; }          # detail line
msg_ok()    { spin_stop; printf ' %s✓%s %s\n' "$GN" "$CL" "$*"; }          # done / fine
msg_plan()  { spin_stop; printf ' %s~%s would: %s\n' "$YW" "$CL" "$*"; }   # --dry-run
msg_warn()  { spin_stop; printf ' %s!%s %s\n' "$YW" "$CL" "$*" >&2; }      # attention
msg_error() { spin_stop; LAST_ERROR=$*; printf ' %s✗%s %s\n' "$RD" "$CL" "$*" >&2; }   # failed
LAST_ERROR=""   # the last error, for the "Try again" box of the dialogs
die()       { msg_error "$*"; exit 1; }
# step: section header; its title is also what the spinner shows meanwhile.
step()      { spin_stop; SPIN_TEXT=${*#*  }; printf '\n%s== %s%s\n' "$BD" "$*" "$CL"; }

# --- Spinner ----------------------------------------------------------------------
# Like community-scripts' msg_info spinner, but standalone: http() starts it
# for every request, so slow answers (or rate-limit waits) show activity.
# It only appears after 0.3 s (fast requests don't flicker), draws on the
# terminal (/dev/tty, because http() runs inside $(...) whose stdout is
# captured), and only when stdout is a terminal too (never in logs or tests).
SPIN_PID="" SPIN_TEXT="Talking to deSEC" SPIN_OK=0
SPIN_FRAMES=(⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏)
spin_start() {
  [[ $SPIN_OK == 1 ]] || return 0
  spin_stop
  local text=${1:-$SPIN_TEXT}
  (
    trap 'exit 0' TERM
    sleep 0.3
    i=0
    while :; do
      printf '\r %s%s%s %s… ' "$YW" "${SPIN_FRAMES[i++ % ${#SPIN_FRAMES[@]}]}" "$CL" "$text" >/dev/tty
      sleep 0.1
    done
  ) &
  SPIN_PID=$!
}
spin_stop() {
  [[ -n $SPIN_PID ]] || return 0
  kill "$SPIN_PID" 2>/dev/null || true
  wait "$SPIN_PID" 2>/dev/null || true
  SPIN_PID=""
  printf '\r\e[K' >/dev/tty 2>/dev/null || true
}

# banner: a header like community-scripts' header_info, terminal only.
banner() {
  [[ -t 1 ]] || return 0
  printf '\n%s  ┌─────────────────────────────────────────────────────┐%s\n' "$BL" "$CL"
  printf '%s  │%s  %sdesec-token%s %-40s%s│%s\n' "$BL" "$CL" "$BD" "$CL" "$VERSION" "$BL" "$CL"
  printf '%s  │%s  deSEC API token permissions: show, set and test   %s│%s\n' "$BL" "$CL" "$BL" "$CL"
  printf '%s  └─────────────────────────────────────────────────────┘%s\n' "$BL" "$CL"
}

# --- Help -------------------------------------------------------------------------
usage() {
  cat <<'EOF'
desec-token: inspect, configure and test the permissions of a deSEC API token.

Usage: desec-token.sh [options] [<token-name>]
       desec-token.sh --show [<token-name>]      (no name: list all tokens)

With a terminal, anything missing is asked for (a menu for the rules).

What the token may write (repeatable, mix freely; "*" = any, "@" = apex):
  --allow DOMAIN[/SUBNAME[/TYPE]]  allow writes, e.g.  example.com
                                   (whole domain), example.com/www/A,
                                   example.com/*/TXT, '*/*/A' (A everywhere)
  --deny  DOMAIN[/SUBNAME[/TYPE]]  explicit deny inside a wider allow
  --acme NAME                      ACME DNS-01: TXT _acme-challenge.<NAME>
                                   (host.example.com, '*.example.com')
  --dyndns NAME                    A and AAAA records at NAME
  --default deny|allow             records no rule covers: deny = only the rules
                                   are writable (default), allow = everything
                                   except the --deny rules
  --read-only                      no write rules on purpose (reads only)
  -z, --zone ZONE                  read --acme/--dyndns names relative to ZONE
                                   (default: the account domain they end in)
  --prune                          delete existing policies not listed

Token settings (for a new token, or changed on an existing one):
  --create                 create the token if it doesn't exist
  --secret-file FILE       new token: write its secret to FILE (0600, must not
                           exist) instead of the terminal; needed without one
  --subnet CIDR            only usable from this IP/subnet (repeatable);
                           'any' = no restriction
  --max-age D              expire D after creation ('none' = never)
  --max-unused D           expire after D unused ('none' = never)
                           D in deSEC's format: 'DD HH:MM:SS', e.g. '90 00:00:00'
  --perm-create-domain     may create domains (policies don't limit this)
  --perm-delete-domain     may delete domains (needs write on all their records)
  --auto-policy            domains it creates get a write policy for it
  (perm_manage_tokens is always turned off: it would let the token undo all this)

Other:
  --show                   print the token's settings and policies, change nothing
  --no-test                skip the live write test
  -n, --dry-run            show what would change, change nothing
  -y, --yes                answer yes to confirmations (for scripts)
  --revoke-admin           delete the admin token when done (deSEC log out)
  --plain                  line prompts instead of whiptail dialogs
  -h, --help | -V, --version

Environment (optional, for non-interactive use; prompts are safer):
  DESEC_ADMIN_TOKEN  admin secret (needs perm_manage_tokens)
  DESEC_TOKEN        secret of the token being configured (for the test)
  DESEC_API          API base URL (default https://desec.io/api/v1)
  NO_COLOR           disable colours

Examples:
  desec-token.sh                                         # menu
  desec-token.sh --show
  desec-token.sh --acme host.example.com --acme '*.example.com' certbot
  desec-token.sh --create --subnet 192.0.2.10/32 --dyndns home.example.dedyn.io router
  desec-token.sh --allow example.com --deny example.com/@/NS --deny example.com/@/DS ci
EOF
}

# --- Settings (filled by parse_args) -------------------------------------------------
NAME=""                    # the token's name in deSEC
RAW_RULES=()               # "acme:NAME" "dyndns:NAME" "allow:SPEC" "deny:SPEC", resolved by step_rules
DEFAULT_WRITE=false        # perm_write of the (*,*,*) default policy
DEFAULT_GIVEN=0            # 1: --default was given (the menu then keeps it)
PICK_ID=""                 # id of the token picked from the list (pick_token)
MENU=0                     # 1: the rules come from the menu (the full list, see menu_rules)
READ_ONLY=0                # 1: no write rules, on purpose
ZONE=""                    # -z: zone for --acme/--dyndns names
PRUNE=0                    # 1: delete policies not listed
CREATE=0                   # 1: create the token if missing
SECRET_FILE=""             # where a new token's secret goes (else the terminal)
SUBNETS=()                 # --subnet values ("any" = no restriction)
MAX_AGE="" MAX_UNUSED=""   # --max-age/--max-unused ("" = not given, "none" = null)
PERM_CREATE=0 PERM_DELETE=0 AUTO_POLICY=0
SHOW=0 TEST=1 DRY=0 YES=0 REVOKE=0
PLAIN=0                    # 1: --plain, line prompts even when whiptail exists

# --- State shared between the steps ------------------------------------------------
ADMIN=""                   # admin secret
TOKEN=""                   # secret of the token being configured (for the test)
NEW_SECRET=""              # set only when we created the token
CREATED_ID=""              # id of a token we created (cleanup deletes it if unscoped)
SCOPED=0                   # 1 once the policies are in place
ID=""                      # id of the token ("" = doesn't exist yet)
TOK=""                     # that token's JSON
TOKENS_JSON=""             # all tokens (from the admin check)
DOMAINS=()                 # the account's domain names
DOMAINS_JSON=""            # the same with their minimum_ttl
RULES_JSON='[]'            # the wanted policies, except the default
POL_FINAL='[]'             # the token's policies after applying
FAIL=0                     # 1 if any test failed
TESTED=0                   # number of policy checks that ran
CHECK_CODE=""              # HTTP status of the last secret check
HAVE_TTY=0                 # 1 if we can talk to a terminal, see detect_tty
USE_WT=0                   # 1: ask with whiptail dialogs, see detect_tty
WORK="" BODY="" HDRS=""    # private temp dir, last response body and headers
RAND=""                    # random suffix for test record names

# Shared jq definitions, prepended to jq programs that need them.
#   sub_disp / pol_label: a policy as "domain/subname/type" with * for any, @ for apex
#   allowed($d;$s;$t): deSEC's matching rule, applied to an array of policies:
#     no policies = allowed; else the first matching key in priority order
#     decides; no match at all = denied.
JQLIB='
def sub_disp: if .subname == null then "*" elif .subname == "" then "@" else .subname end;
def pol_label: "\(.domain // "*")/\(sub_disp)/\(.type // "*")";
def allowed($d; $s; $t):
  if length == 0 then true else
    . as $p
    | [[$d,$s,$t],[$d,$s,null],[$d,null,$t],[$d,null,null],[null,$s,$t],[null,$s,null],[null,null,$t],[null,null,null]]
    | map(. as $k | $p[] | select(.domain==$k[0] and .subname==$k[1] and .type==$k[2]) | .perm_write)
    | if length > 0 then .[0] else false end
  end;
'

# need_arg OPTION ARGS...: an option that takes a value must have one.
need_arg() { [[ $# -ge 2 ]] || { msg_error "$1 needs a value (see --help)"; exit 2; }; }

parse_args() {
  while [[ $# -gt 0 ]]; do
    case $1 in
      --allow)              need_arg "$@"; RAW_RULES+=("allow:$2"); shift 2 ;;
      --deny)               need_arg "$@"; RAW_RULES+=("deny:$2"); shift 2 ;;
      --acme)               need_arg "$@"; RAW_RULES+=("acme:$2"); shift 2 ;;
      --dyndns)             need_arg "$@"; RAW_RULES+=("dyndns:$2"); shift 2 ;;
      --default)            need_arg "$@"
                            DEFAULT_GIVEN=1
                            case $2 in deny) DEFAULT_WRITE=false ;; allow) DEFAULT_WRITE=true ;;
                              *) msg_error "--default is deny or allow"; exit 2 ;; esac
                            shift 2 ;;
      --read-only)          READ_ONLY=1; shift ;;
      -z | --zone)          need_arg "$@"; ZONE=${2,,}; ZONE=${ZONE%.}; shift 2 ;;
      --prune)              PRUNE=1; shift ;;
      --create)             CREATE=1; shift ;;
      --secret-file)        need_arg "$@"; SECRET_FILE=$2; shift 2 ;;
      --subnet)             need_arg "$@"; SUBNETS+=("$2"); shift 2 ;;
      --max-age)            need_arg "$@"; MAX_AGE=$2; shift 2 ;;
      --max-unused)         need_arg "$@"; MAX_UNUSED=$2; shift 2 ;;
      --perm-create-domain) PERM_CREATE=1; shift ;;
      --perm-delete-domain) PERM_DELETE=1; shift ;;
      --auto-policy)        AUTO_POLICY=1; shift ;;
      --show)               SHOW=1; shift ;;
      --no-test)            TEST=0; shift ;;
      -n | --dry-run)       DRY=1; shift ;;
      -y | --yes)           YES=1; shift ;;
      --revoke-admin)       REVOKE=1; shift ;;
      --plain)              PLAIN=1; shift ;;
      -h | --help)          usage; exit 0 ;;
      -V | --version)       echo "desec-token $VERSION"; exit 0 ;;
      --)                   shift; break ;;
      -?*)                  msg_error "unknown option $1 (see --help)"; exit 2 ;;
      *)                    break ;;
    esac
  done
  if [[ $# -gt 0 ]]; then NAME=$1; shift; fi
  [[ $# -eq 0 ]] || { msg_error "unexpected argument '$1' (rules are given with --allow/--acme/...; see --help)"; exit 2; }
}

# check_args: sanity checks before touching the network, so a typo never gets
# as far as changing a token.
check_args() {
  local s
  if [[ $SHOW == 1 ]]; then return 0; fi
  if [[ $READ_ONLY == 1 && ${#RAW_RULES[@]} -gt 0 ]]; then msg_error "--read-only and write rules contradict each other"; exit 2; fi
  if [[ $AUTO_POLICY == 1 && $DEFAULT_WRITE == true ]]; then
    msg_error "--auto-policy needs --default deny (deSEC refuses it next to a permissive default)"; exit 2
  fi
  for s in "$MAX_AGE" "$MAX_UNUSED"; do
    [[ -z $s || $s == none || $s =~ ^([0-9]+\ )?([0-9]+:)?([0-9]+:)?[0-9]+(\.[0-9]+)?$ ]] ||
      { msg_error "odd duration '$s'; use deSEC's format 'DD HH:MM:SS' (e.g. '90 00:00:00') or 'none'"; exit 2; }
  done
  # --secret-file only makes sense for a new token, and must be a NEW file in
  # a folder we can write to. Checked now, because finding out after creating
  # the token would lose the secret (deSEC shows it only once).
  if [[ -n $SECRET_FILE ]]; then
    [[ $CREATE == 1 ]] || { msg_error "--secret-file only applies with --create"; exit 2; }
    [[ ! -e $SECRET_FILE && ! -L $SECRET_FILE ]] || { msg_error "--secret-file $SECRET_FILE already exists; pick a new file"; exit 2; }
    [[ -w $(dirname -- "$SECRET_FILE") ]] || { msg_error "can't write to the folder of --secret-file $SECRET_FILE"; exit 2; }
  fi
  # Without a terminal nothing can be asked: everything must be given. And a
  # run without rules must say so (--read-only), so a bare `desec-token name`
  # in a script never quietly changes a token.
  if [[ $HAVE_TTY != 1 ]]; then
    if [[ -z $NAME ]] || [[ ${#RAW_RULES[@]} -eq 0 && $READ_ONLY != 1 ]]; then usage >&2; exit 2; fi
    if [[ $CREATE == 1 && $DRY != 1 && -z $SECRET_FILE ]]; then
      msg_error "--create without a terminal needs --secret-file (the new secret can't be shown)"; exit 2
    fi
  fi
}

check_tools() {
  local t
  for t in curl jq; do
    command -v "$t" >/dev/null || die "missing $t (Debian/Ubuntu: apt install $t)"
  done
}

# detect_tty: HAVE_TTY=1 if /dev/tty can really be opened. That's where
# prompts are read from, so they work even under `bash -c "$(curl ...)"` and
# with stdin/stdout redirected. It fails with no controlling terminal (cron, CI).
# With a terminal, also decide how to ask: whiptail dialogs (full-screen
# boxes, the community-scripts look) when whiptail is installed (Debian and
# Ubuntu usually have it) and TERM can draw them, else plain line prompts.
# --plain forces the line prompts. The spinner needs stdout on a terminal too.
detect_tty() {
  if [[ -r /dev/tty ]] && { : </dev/tty; } 2>/dev/null; then HAVE_TTY=1; fi
  [[ $HAVE_TTY == 1 ]] || return 0
  if [[ $PLAIN == 0 && ${TERM:-dumb} != dumb ]] && command -v whiptail >/dev/null 2>&1; then USE_WT=1; fi
  if [[ -t 1 ]]; then SPIN_OK=1; fi
}

# --- Asking: whiptail or line prompts ---------------------------------------------
# Every question goes through these ui_* functions, which pick the dialog or
# the line prompt. whiptail draws on its stdout and prints the answer on its
# stderr: "2>&1 >/dev/tty </dev/tty" sends the drawing to the terminal and
# captures the answer, whatever stdin/stdout/stderr are redirected to.
# Answers never pass through a command line, so secrets stay out of `ps`.
# Cancel/Esc in a dialog: questions stop the run (ui_cancel), menus return 1.
WT_BACK="desec-token $VERSION  ·  deSEC API token permissions"
ui_cancel() { die "cancelled"; }

# wt_height TEXT EXTRA: dialog height for TEXT plus EXTRA lines, fitted to the terminal.
wt_height() {
  local n max
  n=$(($(printf '%s\n' "$1" | wc -l) + $2))
  max=$(($(tput lines 2>/dev/null </dev/tty || echo 24) - 2))
  [[ $n -le $max ]] || n=$max
  printf '%s' "$n"
}
WT_W=76   # dialog width (fits an 80-column terminal)

# ui_input TITLE TEXT VAR [DEFAULT]: one line of text into VAR (may be empty).
ui_input() {
  local title=$1 text=$2 var=$3 def=${4-} a
  spin_stop
  if [[ $USE_WT == 1 ]]; then
    a=$(whiptail --backtitle "$WT_BACK" --title "$title" --inputbox "$text" "$(wt_height "$text" 8)" "$WT_W" "$def" 2>&1 >/dev/tty </dev/tty) || ui_cancel
  else
    printf '   %s\n' "${text//$'\n'/$'\n'   }"
    read -rp "   > " a </dev/tty || a=""
    a=${a:-$def}
  fi
  printf -v "$var" '%s' "$a"
}

# ui_secret TITLE TEXT VAR [optional]: hidden input into VAR. With
# "optional", Cancel gives an empty answer instead of stopping the run, and
# line mode shows TEXT above the prompt (it's longer then).
ui_secret() {
  local title=$1 text=$2 var=$3 opt=${4:-} a
  spin_stop
  if [[ $USE_WT == 1 ]]; then
    if ! a=$(whiptail --backtitle "$WT_BACK" --title "$title" --passwordbox "$text" "$(wt_height "$text" 8)" "$WT_W" 2>&1 >/dev/tty </dev/tty); then
      [[ $opt == optional ]] || ui_cancel
      a=""
    fi
  elif [[ $opt == optional ]]; then
    printf '   %s\n' "${text//$'\n'/$'\n'   }"
    read -rsp "   secret (paste, then Enter; nothing will show; Enter alone skips): " a </dev/tty || a=""
    echo
  else
    read -rsp "   $text (paste, then Enter; nothing will show): " a </dev/tty || a=""
    echo
  fi
  printf -v "$var" '%s' "$a"
}

# ui_yesno TEXT [DEFAULT yes|no] [YES-LABEL] [NO-LABEL]: 0 = yes. Esc = no.
ui_yesno() {
  local text=$1 def=${2:-no} y=${3:-Yes} n=${4:-No} a
  local -a extra=()
  spin_stop
  if [[ $USE_WT == 1 ]]; then
    [[ $def == yes ]] || extra=(--defaultno)
    whiptail --backtitle "$WT_BACK" --title "Confirm" "${extra[@]}" --yes-button "$y" --no-button "$n" \
      --yesno "$text" "$(wt_height "$text" 7)" "$WT_W" >/dev/tty </dev/tty 2>&1
    return
  fi
  # Line mode: answer with the first letter of a label; Enter = the default.
  local yk=${y,,} nk=${n,,}
  yk=${yk:0:1} nk=${nk:0:1}
  if [[ $def == yes ]]; then
    read -rp "   $text [${y^^}/$n] " a </dev/tty || return 1
    [[ ${a,,} != "$nk"* || -z $a ]]
  else
    read -rp "   $text [$y/${n^^}] " a </dev/tty || return 1
    [[ -n $a && ${a,,} == "$yk"* ]]
  fi
}

# ui_menu TITLE TEXT VAR TAG ITEM [TAG ITEM...]: pick one, its TAG into VAR.
# Only the ITEMs are shown (--notags): tags are internal names. Returns 1 on
# Cancel. Line mode numbers the entries and asks for a number.
ui_menu() {
  local title=$1 text=$2 var=$3 a i
  shift 3
  local -a pairs=("$@") tags=()
  for ((i = 0; i < ${#pairs[@]}; i += 2)); do tags+=("${pairs[i]}"); done
  spin_stop
  if [[ $USE_WT == 1 ]]; then
    a=$(whiptail --backtitle "$WT_BACK" --title "$title" --notags --menu "$text" "$(wt_height "$text" $((${#tags[@]} + 8)))" "$WT_W" "${#tags[@]}" "${pairs[@]}" 2>&1 >/dev/tty </dev/tty) || return 1
  else
    printf '\n   %s\n' "${text//$'\n'/$'\n'   }"
    for ((i = 0; i < ${#tags[@]}; i++)); do printf '     %2d) %s\n' $((i + 1)) "${pairs[2 * i + 1]:-${pairs[2 * i]}}"; done
    while :; do
      read -rp "   number: " i </dev/tty || return 1
      if [[ $i =~ ^[0-9]+$ ]] && [[ $i -ge 1 && $i -le ${#tags[@]} ]]; then a=${tags[i - 1]}; break; fi
    done
  fi
  printf -v "$var" '%s' "$a"
}

# ui_checklist TITLE TEXT VAR OK-LABEL TAG ITEM on|off [TAG ITEM on|off...]:
# tick any number of entries; the ticked TAGs go into VAR, one per line.
# Returns 1 on Cancel (the caller then changes nothing). In dialogs Space
# ticks and Enter confirms; line mode shows [*]/[ ] and asks for numbers to
# switch, until an empty Enter.
ui_checklist() {
  local title=$1 text=$2 var=$3 ok=$4 a="" i n
  shift 4
  local -a tags=() items=() state=() wl=() nums=()
  while [[ $# -ge 3 ]]; do tags+=("$1"); items+=("$2"); state+=("$3"); shift 3; done
  spin_stop
  if [[ $USE_WT == 1 ]]; then
    for ((i = 0; i < ${#tags[@]}; i++)); do wl+=("${tags[i]}" "${items[i]}" "${state[i]^^}"); done
    a=$(whiptail --backtitle "$WT_BACK" --title "$title" --notags --separate-output --ok-button "$ok" \
      --checklist "$text" "$(wt_height "$text" $((${#tags[@]} + 8)))" "$WT_W" "${#tags[@]}" "${wl[@]}" 2>&1 >/dev/tty </dev/tty) || return 1
  else
    printf '\n   %s\n' "${text//$'\n'/$'\n'   }"
    while :; do
      for ((i = 0; i < ${#tags[@]}; i++)); do
        printf '     %2d) [%s] %s\n' $((i + 1)) "$([[ ${state[i]} == on ]] && echo '*' || echo ' ')" "${items[i]}"
      done
      read -rp "   numbers to tick/untick, or Enter for $ok: " a </dev/tty || return 1
      [[ -n $a ]] || break
      read -ra nums <<<"$a"    # read -a: a stray * stays literal
      for n in "${nums[@]}"; do
        if [[ $n =~ ^[0-9]+$ ]] && [[ $n -ge 1 && $n -le ${#tags[@]} ]]; then
          if [[ ${state[n - 1]} == on ]]; then state[n - 1]=off; else state[n - 1]=on; fi
        fi
      done
    done
    a=""
    for ((i = 0; i < ${#tags[@]}; i++)); do [[ ${state[i]} != on ]] || a+="${tags[i]}"$'\n'; done
  fi
  printf -v "$var" '%s' "$a"
}

# ui_note TEXT: tell the user something went wrong, then the caller asks
# again. A message box in dialog mode (else it would vanish behind the next
# dialog), an error line otherwise.
ui_note() {
  if [[ $USE_WT == 1 ]]; then
    spin_stop
    whiptail --backtitle "$WT_BACK" --title "Try again" --msgbox "$1" "$(wt_height "$1" 7)" "$WT_W" >/dev/tty </dev/tty 2>&1 || true
  else
    msg_error "$1"
  fi
}

# confirm "question": yes with --yes, no without a terminal, else ask (default no).
confirm() {
  if [[ $YES == 1 ]]; then msg_info "$1 yes (--yes)"; return 0; fi
  [[ $HAVE_TTY == 1 ]] || return 1
  ui_yesno "$1" no
}

# --- Temp dir and cleanup -------------------------------------------------------------
setup_work() {
  WORK=$(mktemp -d)            # private: mktemp creates it 0700
  chmod 700 "$WORK"
  BODY=$WORK/body HDRS=$WORK/headers
  RAND=$(od -An -N4 -tx1 /dev/urandom | tr -d ' \n')
  trap cleanup EXIT
  trap 'exit 130' INT TERM     # Ctrl+C: exit, which runs cleanup via EXIT
}

cleanup() {
  spin_stop
  # A token we just created has FULL power until its default policy exists.
  # If we stopped before it was scoped (error, Ctrl+C), delete it rather than
  # leave an all-powerful token behind (its secret was never shown anyway).
  # Run in a subshell: a die inside http() must not end this trap early.
  if [[ -n $CREATED_ID && $SCOPED == 0 && -n $ADMIN ]]; then
    printf '\n'; msg_warn "stopped before the new token was scoped; deleting it"
    (http DELETE "/auth/tokens/$CREATED_ID/" "$ADMIN" >/dev/null 2>&1) || true
  fi
  # A token we created and scoped stays, so its secret must not be lost when
  # we stop later (a failed test, a long rate limit, Ctrl+C): deSEC never
  # shows it again. Hand it over now, the same way finish() would.
  if [[ -n $NEW_SECRET && $SCOPED == 1 ]]; then
    printf '\n'; msg_warn "stopped after the new token was scoped; its rules are in place, but the test didn't finish"
    hand_over_secret || true
  fi
  [[ -z $WORK ]] || rm -rf "$WORK"
  ADMIN="" TOKEN="" NEW_SECRET=""
}

# --- HTTP -------------------------------------------------------------------------
# auth_cfg SECRET: a curl config line with the Authorization header. Fed to
# curl through -K <(...), a pipe, so the secret never shows in `ps` and never
# touches the disk. printf is a bash builtin: no process gets it as argv.
auth_cfg() { printf 'header = "Authorization: Token %s"\n' "$1"; }

# http METHOD PATH SECRET [JSON]: call the deSEC API.
# Prints the HTTP status code; the body lands in $BODY, the headers in $HDRS.
# Use as code=$(http GET /path "$secret"). 000 = no answer at all.
# Rate limits: on 429 deSEC says in Retry-After how many seconds until the
# next request is allowed. We wait exactly that (5 s if missing) and retry, up
# to 5 times. A wait over 5 minutes (an hourly or daily limit) isn't worth
# sitting through: we stop and say how long, since a rerun continues anyway.
RATE_MAX_WAIT=300
http() {
  local m=$1 path=$2 tok=$3 data=${4-} code try=0 wait
  local -a args=(-sS -A "desec-token/$VERSION" -o "$BODY" -D "$HDRS" -w '%{http_code}' -X "$m" "$API$path")
  [[ -z $data ]] || args+=(-H 'Content-Type: application/json' --data-binary "$data")
  while :; do
    spin_start
    code=$(curl "${args[@]}" -K <(auth_cfg "$tok")) || code=000
    spin_stop
    if [[ $code == 429 ]]; then
      wait=$(tr -d '\r' <"$HDRS" | awk 'tolower($1)=="retry-after:" {print int($2)}' | tail -n1)
      [[ $wait =~ ^[0-9]+$ && $wait -gt 0 ]] || wait=5
      if [[ $wait -gt $RATE_MAX_WAIT ]]; then
        die "deSEC's rate limit asks to wait $((wait / 60 + 1)) min ($(detail)). Nothing is lost: run the same command again later"
      fi
      if [[ $((try += 1)) -le 5 ]]; then
        printf '   %srate-limited by deSEC, waiting %ss%s\n' "$DM" "$wait" "$CL" >&2
        spin_start "deSEC rate limit: waiting ${wait}s"
        sleep "$((wait + 1))"   # +1: the sliding window frees the slot just after
        spin_stop
        continue
      fi
      die "still rate-limited by deSEC after 5 waits; run again later"
    fi
    [[ $code != 000 ]] || die "can't reach $API (network, DNS or proxy problem)"
    printf '%s' "$code"
    return 0
  done
}

# pace: keep RRset writes under deSEC's 2 per second per domain. Called
# before every write in the test; token/policy calls have looser limits.
pace() { sleep 0.6; }

# detail: deSEC's error message from the last body, for error lines (300 chars max).
detail() { jq -rc '.detail // .' "$BODY" 2>/dev/null | head -c 300 || head -c 300 "$BODY"; }

# --- Secrets ------------------------------------------------------------------------
# ask_secret PROMPT VAR CHECK_PATH [OPTIONAL-TEXT]: hidden prompt until deSEC accepts the
# secret. Strips stray whitespace (pasting often adds some), rejects token IDs
# (a UUID is the common mix-up: the web interface lists IDs, the secret is
# only shown once at creation), checks the shape, then calls CHECK_PATH with
# it. 401 = unknown, ask again. Any other status is left in $CHECK_CODE for
# the caller (e.g. 403 = valid but not allowed). Only the length and the last
# 4 characters are ever shown, to compare with your password manager.
# With OPTIONAL-TEXT, that's the question shown, and an empty answer (or
# Cancel) returns 1 instead of asking again.
ask_secret() {
  local prompt=$1 var=$2 check=$3 opt=${4:-} v
  while :; do
    [[ $HAVE_TTY == 1 ]] || die "no terminal to ask for the $prompt; set it in the environment (see --help)"
    if [[ -n $opt ]]; then ui_secret "${prompt^}" "$opt" v optional; else ui_secret "${prompt^}" "$prompt" v; fi
    v=${v//[$'\r\n\t ']/}
    if [[ -z $v && -n $opt ]]; then return 1; fi
    if [[ -z $v ]]; then
      ui_note "Nothing arrived; try again (in many terminals: right-click or Ctrl+Shift+V to paste)."; continue
    fi
    if [[ ${v,,} =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]]; then
      ui_note "That's a token ID (UUID), not its secret. The secret is shown only once, when the token is created."; continue
    fi
    if [[ ! $v =~ ^[A-Za-z0-9_-]{20,64}$ ]]; then
      ui_note "Received ${#v} characters, which doesn't look like a deSEC secret; try again."; continue
    fi
    CHECK_CODE=$(http GET "$check" "$v")
    if [[ $CHECK_CODE == 401 ]]; then
      ui_note "Received ${#v} characters ending …${v: -4}, but deSEC doesn't know this secret (401). Try again, or Cancel."; continue
    fi
    msg_ok "received ${#v} characters ending …${v: -4} (compare with your password manager)"
    printf -v "$var" '%s' "$v"
    return 0
  done
}

# use_env_secret VALUE VAR CHECK_PATH LABEL: the same check for a secret from
# the environment, without retry: a wrong one stops the run.
use_env_secret() {
  local v=${1//[$'\r\n\t ']/}
  CHECK_CODE=$(http GET "$3" "$v")
  [[ $CHECK_CODE != 401 ]] || die "$4 from the environment is not a valid deSEC secret (401)"
  msg_ok "$4 taken from the environment, ending …${v: -4}"
  printf -v "$2" '%s' "$v"
}

# --- 1. Admin token ------------------------------------------------------------------
# Changing a token needs ANOTHER token with perm_manage_tokens (a token can't
# be trusted to scope itself). GET /auth/tokens/ is both the check and the
# token list we need later. (Up to 500 tokens; deSEC paginates beyond that.)
step_admin() {
  step "1/6  Admin token"
  msg_info "Needs 'perm_manage_tokens' (deSEC web interface: Token Management → Can manage tokens)."
  msg_info "Tip: create a temporary one for this, and delete it afterwards (or use --revoke-admin)."
  if [[ -n ${DESEC_ADMIN_TOKEN:-} ]]; then
    use_env_secret "$DESEC_ADMIN_TOKEN" ADMIN /auth/tokens/ DESEC_ADMIN_TOKEN
  else
    ask_secret "admin secret" ADMIN /auth/tokens/
  fi
  case $CHECK_CODE in
    200) msg_ok "can manage tokens" ;;
    403) die "this token can't manage tokens (403). Turn on 'Can manage tokens' for it, or use another one" ;;
    *)   die "unexpected answer from deSEC ($CHECK_CODE): $(detail)" ;;
  esac
  TOKENS_JSON=$(cat "$BODY")
  if [[ $API != https://* ]]; then msg_warn "DESEC_API is not https ($API): only use that for testing"; fi
}

# --- 2. Domains -----------------------------------------------------------------------
# The account's domains: rules must name one of them (or "*"), and --acme /
# --dyndns names are split into domain + record name with them.
step_domains() {
  local code
  step "2/6  Domains"
  code=$(http GET /domains/ "$ADMIN")
  [[ $code == 200 ]] || die "can't list your domains ($code): $(detail)"
  DOMAINS_JSON=$(cat "$BODY")
  mapfile -t DOMAINS < <(jq -r '.[].name' <<<"$DOMAINS_JSON")
  [[ ${#DOMAINS[@]} -gt 0 ]] || die "this account has no domains yet; add one in deSEC first"
  msg_ok "${#DOMAINS[@]} in the account: ${DOMAINS[*]}"
  if [[ -n $ZONE ]] && ! is_domain "$ZONE"; then die "-z $ZONE is not in this deSEC account"; fi
}

is_domain() { printf '%s\n' "${DOMAINS[@]}" | grep -qxF -- "$1"; }

# min_ttl DOMAIN: records can't have a lower TTL than the domain's minimum.
min_ttl() { jq -r --arg d "$1" '.[] | select(.name==$d) | .minimum_ttl // 3600' <<<"$DOMAINS_JSON"; }

# pick_domain [any]: numbered list of the account's domains -> PICKED.
# With "any", 0 means every domain (PICKED="~", the null marker).
# Returns 1 on Cancel.
pick_domain() {
  local d
  local -a items=()
  for d in "${DOMAINS[@]}"; do items+=("$d" "$d"); done
  [[ ${1:-} != any ]] || items+=("*" "* (any domain)")
  ui_menu "Domain" "Which domain?" PICKED "${items[@]}" || return 1
  [[ $PICKED != "*" ]] || PICKED="~"
}

# --- 3. Token: find it, or --show ------------------------------------------------------
# pick_token: no name given, a terminal: choose one of the account's tokens
# (picked by id, so even duplicate or empty names work), or "New token",
# which asks for a name and creates it. The list comes from the admin check:
# no extra requests.
pick_token() {
  local c n
  local -a items=()
  while IFS=$US read -r c n; do items+=("$c" "$n"); done < <(jq -r --arg us "$US" '
    def pad($n): . + ((" " * ($n - length)) // "");
    sort_by(.name | ascii_downcase)[]
    | [.id, ((.name | if . == "" then "(no name)" else . end | .[0:28] | pad(28))
             + "  last used " + ((.last_used // "never") | .[0:10] | pad(10))
             + (if .is_valid then "" else "  EXPIRED" end)
             + (if .mfa != null then "  login token" else "" end)
             + (if .perm_manage_tokens then "  can manage tokens" else "" end))]
    | join($us)' <<<"$TOKENS_JSON")
  items+=(new "New token: type a name")
  ui_menu "Token" "Which token? Choose one to see and change what it may write,"$'\n'"or make a new one. (Changing the admin token you're using is"$'\n'"best avoided: scoping it takes away its token management.)" c "${items[@]}" || die "cancelled; nothing was changed"
  if [[ $c == new ]]; then
    while [[ -z $NAME ]]; do
      ui_input "New token" "Name for the new token (as it will show in Token Management)." NAME
    done
    if [[ $(jq --arg n "$NAME" '[.[] | select(.name==$n)] | length' <<<"$TOKENS_JSON") == 0 ]]; then
      CREATE=1                 # chosen in the menu: no second "create it?"
    else
      ui_note "A token named '$NAME' exists already: using that one."
    fi
  else
    PICK_ID=$c
    NAME=$(jq -r --arg i "$c" '.[] | select(.id==$i) | .name | if . == "" then "(no name)" else . end' <<<"$TOKENS_JSON")
  fi
}


# Names aren't unique in deSEC, so we refuse to guess between several.
find_token() {
  local -a ids
  local code
  step "3/6  Token '$NAME'"
  if [[ -n $PICK_ID ]]; then ids=("$PICK_ID")
  else mapfile -t ids < <(jq -r --arg n "$NAME" '.[] | select(.name==$n) | .id' <<<"$TOKENS_JSON"); fi
  case ${#ids[@]} in
    0) ID=""; TOK="" ;;
    1) ID=${ids[0]} ;;
    *) die "${#ids[@]} tokens are named '$NAME'; names must be unique for this tool. Rename or delete the extras" ;;
  esac
  if [[ -z $ID ]]; then
    [[ $SHOW != 1 ]] || die "no token named '$NAME' (desec-token.sh --show lists them)"
    if [[ $CREATE != 1 ]]; then
      # An interactive offer only: --yes alone must never create tokens.
      if [[ $HAVE_TTY == 1 && $YES != 1 ]] && confirm "No token named '$NAME'. Create it?"; then
        CREATE=1
      else
        die "no token named '$NAME'. Check the name (desec-token.sh --show), or add --create"
      fi
    fi
    msg_info "doesn't exist yet: will be created"
    return 0
  fi
  msg_ok "found it"
  code=$(http GET "/auth/tokens/$ID/" "$ADMIN")
  [[ $code == 200 ]] || die "can't read the token ($code): $(detail)"
  TOK=$(cat "$BODY")
  code=$(http GET "/auth/tokens/$ID/policies/rrsets/" "$ADMIN")
  [[ $code == 200 ]] || die "can't read its policies ($code): $(detail)"
  POL_FINAL=$(cat "$BODY")
  show_token "$TOK" "$POL_FINAL"
}

# show_token TOKEN_JSON POLICIES_JSON: everything about one token, in words.
# (The owner's email is left out on purpose: output gets pasted around.)
show_token() {
  local t=$1 p=$2 n
  msg_info "id: $(jq -r .id <<<"$t")   created: $(jq -r '.created // "?"' <<<"$t")   last used: $(jq -r '.last_used // "never"' <<<"$t")"
  msg_info "usable from: $(jq -r '.allowed_subnets | join(", ")' <<<"$t")"
  msg_info "expiry: max_age=$(jq -r '.max_age // "none"' <<<"$t"), max_unused_period=$(jq -r '.max_unused_period // "none"' <<<"$t")"
  msg_info "flags: $(jq -r '[to_entries[] | select(.key|startswith("perm_")) | "\(.key)=\(.value)"] + ["auto_policy=\(.auto_policy // false)"] | join(", ")' <<<"$t")"
  [[ $(jq -r .is_valid <<<"$t") == true ]] || msg_warn "EXPIRED (max_age or max_unused_period); fixing its expiry revives it"
  [[ $(jq -r '.mfa' <<<"$t") == null ]] || msg_warn "this is a login token, not an API token; better use a dedicated one"
  [[ $(jq -r '.user_override // empty' <<<"$t") == "" ]] || msg_warn "it acts on behalf of another account (user_override)"
  [[ $(jq -r '.perm_manage_tokens' <<<"$t") != true ]] || msg_warn "perm_manage_tokens: it can change any token, including removing its own policies"
  n=$(jq length <<<"$p")
  if [[ $n == 0 ]]; then
    msg_warn "no policies: it can write EVERY record in EVERY domain"
  else
    msg_info "policies ($n), most specific first; anything not matched falls to the default (*/*/*):"
    show_policies "$p"
    [[ $(jq "$JQLIB"'any(.[]; .domain==null and .subname==null and .type==null and .perm_write)' <<<"$p") != true ]] ||
      msg_warn "the default policy ALLOWS writes: every record no deny rule covers is writable, in every domain"
  fi
}

# show_policies JSON: one line per policy, ordered like deSEC's matching
# (specific before generic), "allow"/"deny" and domain/subname/type.
show_policies() {
  jq -r "$JQLIB"'
    sort_by([.domain == null, .subname == null, .type == null, .domain, .subname, .type])[]
    | "     \(if .perm_write then "allow" else "deny "end)  \(pol_label)"' <<<"$1"
}

# show_all: --show without a name, one line per token (no extra requests, so
# it stays well inside the token-management rate limit).
show_all() {
  step "Tokens"
  jq -r '.[] | "     \(.name | if . == "" then "(no name)" else . end)   \(if .is_valid then "" else "EXPIRED  " end)\(if .mfa != null then "login  " else "" end)from \(.allowed_subnets | join(","))   last used \(.last_used // "never")\([to_entries[] | select((.key|startswith("perm_")) and .value) | "  " + .key] | join(""))"' <<<"$TOKENS_JSON"
  msg_info "details and policies of one: desec-token.sh --show <name>"
}

# --- 4. Rules ------------------------------------------------------------------------
# A rule is a policy: domain, subname, type ("~" = null = any), allow/deny.
# They're collected in RULES_JSON; add_rule refuses an allow and a deny for
# the same key, and the default key (that's --default).
add_rule() {
  local d=$1 s=$2 t=$3 w=$4 out
  if [[ $d == "~" && $s == "~" && $t == "~" ]]; then
    msg_error "*/*/* is the default policy; use --default allow|deny"; return 1
  fi
  if ! out=$(jq -c --arg d "$d" --arg s "$s" --arg t "$t" --argjson w "$w" '
      def n: if . == "~" then null else . end;
      ($d|n) as $d | ($s|n) as $s | ($t|n) as $t
      | if any(.[]; .domain==$d and .subname==$s and .type==$t and .perm_write != $w) then error("conflict")
        elif any(.[]; .domain==$d and .subname==$s and .type==$t) then .
        else . + [{domain:$d, subname:$s, type:$t, perm_write:$w}] end' <<<"$RULES_JSON" 2>/dev/null); then
    msg_error "both allow and deny for $d/$s/$t"; return 1
  fi
  RULES_JSON=$out
}

# has_rule DOMAIN SUBNAME TYPE true|false ("~" = any): is that rule listed?
has_rule() {
  jq -e --arg d "$1" --arg s "$2" --arg t "$3" --argjson w "$4" '
    def n: if . == "~" then null else . end;
    any(.[]; .domain==($d|n) and .subname==($s|n) and .type==($t|n) and .perm_write==$w)' <<<"$RULES_JSON" >/dev/null
}

# del_rule DOMAIN SUBNAME TYPE ("~" = any): drop that rule, if listed.
del_rule() {
  RULES_JSON=$(jq -c --arg d "$1" --arg s "$2" --arg t "$3" '
    def n: if . == "~" then null else . end;
    ($d|n) as $d | ($s|n) as $s | ($t|n) as $t
    | map(select((.domain==$d and .subname==$s and .type==$t) | not))' <<<"$RULES_JSON")
}

# valid_sub NAME: a record name inside a zone: labels of letters, digits, _
# and -, dots between them, optionally starting with "*." (wildcard record).
valid_sub() { [[ $1 =~ ^(\*\.)?[a-z0-9_]([a-z0-9_.-]*[a-z0-9_])?$ && $1 != *..* ]]; }

# split_name NAME: a full name -> SPLIT_ZONE + SPLIT_SUB (""= apex).
# With -z: relative to that zone (its suffix stripped if present). Without:
# the longest account domain the name ends in (so sub.example.com in an
# account with both example.com and sub.example.com goes to the latter).
split_name() {
  local n=${1,,} d best=""
  n=${n%.}
  if [[ -n $ZONE ]]; then
    SPLIT_ZONE=$ZONE
    if [[ $n == "$ZONE" || $n == @ ]]; then SPLIT_SUB=""
    elif [[ $n == *".$ZONE" ]]; then SPLIT_SUB=${n%".$ZONE"}
    else SPLIT_SUB=$n; fi
  else
    for d in "${DOMAINS[@]}"; do
      if [[ $n == "$d" || $n == *".$d" ]] && [[ ${#d} -gt ${#best} ]]; then best=$d; fi
    done
    [[ -n $best ]] || { msg_error "'$1' isn't in any domain of this account (have: ${DOMAINS[*]}); or pass -z ZONE"; return 1; }
    SPLIT_ZONE=$best
    if [[ $n == "$best" ]]; then SPLIT_SUB=""; else SPLIT_SUB=${n%".$best"}; fi
  fi
  [[ -z $SPLIT_SUB ]] || valid_sub "$SPLIT_SUB" || { msg_error "'$1' is not a valid name"; return 1; }
}

# resolve_rule KIND:ARG: one rule from the command line or the menu.
#   acme   *.example.com -> example.com / _acme-challenge / TXT (a wildcard
#          certificate uses the same challenge record as the bare name)
#   dyndns home.example.com -> example.com / home / A and AAAA
#   allow|deny DOMAIN[/SUBNAME[/TYPE]], "*" = any, "@" = apex
resolve_rule() {
  local kind=${1%%:*} arg=${1#*:} n s d t w extra
  case $kind in
    acme)
      n=${arg,,}; n=${n#\*.}; [[ $n != '*' ]] || n=@
      split_name "$n" || return 1
      s=$SPLIT_SUB
      if [[ $s == _acme-challenge ]]; then s=""; else s=${s#_acme-challenge.}; fi   # prefix typed already
      [[ $s != \*.* ]] || { msg_error "'$arg': only a leading *. makes sense for ACME"; return 1; }
      add_rule "$SPLIT_ZONE" "_acme-challenge${s:+.$s}" TXT true ;;
    dyndns)
      split_name "$arg" || return 1
      add_rule "$SPLIT_ZONE" "$SPLIT_SUB" A true && add_rule "$SPLIT_ZONE" "$SPLIT_SUB" AAAA true ;;
    allow | deny)
      [[ $kind == allow ]] && w=true || w=false
      IFS=/ read -r d s t extra <<<"$arg"
      [[ -z ${extra:-} ]] || { msg_error "'$arg': at most DOMAIN/SUBNAME/TYPE"; return 1; }
      d=${d,,}; d=${d%.}
      if [[ -z $d || $d == '*' ]]; then d="~"
      elif ! is_domain "$d"; then msg_error "'$d' is not in this deSEC account (have: ${DOMAINS[*]})"; return 1; fi
      s=${s:-*}; s=${s,,}
      if [[ $s == '*' ]]; then s="~"; elif [[ $s == @ ]]; then s=""
      elif ! valid_sub "$s"; then msg_error "'$s' is not a valid record name"; return 1; fi
      t=${t:-*}; t=${t^^}
      if [[ $t == '*' ]]; then t="~"
      elif [[ ! $t =~ ^[A-Z0-9]+$ ]]; then msg_error "'$t' is not a record type"; return 1; fi
      add_rule "$d" "$s" "$t" "$w" ;;
    *) msg_error "unknown rule $1"; return 1 ;;
  esac
}

# default_desc [true|false]: the default policy (*/*/*) in words. It decides
# every record no rule covers: deny makes the rules an allow-list, allow
# makes them a block-list. Used by the menu, the summary and the messages,
# so they all say the same.
default_desc() {
  if [[ ${1:-$DEFAULT_WRITE} == true ]]; then
    printf 'ALLOW: everything is writable except the deny rules'
  else
    printf 'deny: only what the rules allow is writable'
  fi
}

# --- The rules menu (a terminal, and no rules on the command line) -------------------
# The menu shows, as a table, exactly the rules that will be on the token,
# the default rule as the last row. For an existing token the table starts
# from its current policies, so nothing is hidden: removing a rule there
# removes the policy (that's PRUNE=1). The menu entries are actions only:
# pick names for certificates or dynDNS, add a custom or whole-domain rule,
# remove rules, change the default rule, apply.

# Record names that already exist, so the ACME and dynDNS lists can offer
# them instead of making you type. Read once, when one of those lists first
# opens: one read per domain (deSEC's cheap DNS reads: 10/s, 50/min), and
# not at all in accounts with more than 10 domains. A domain whose records
# can't be read in one page just offers nothing extra.
declare -A NAMES=()            # domain -> lines "SUBNAME ADDR", ADDR=true if it has A/AAAA (else only CNAME)
NAMES_READ=0
read_names() {
  local d code
  [[ $NAMES_READ == 0 ]] || return 0
  NAMES_READ=1
  [[ ${#DOMAINS[@]} -le 10 ]] || return 0
  for d in "${DOMAINS[@]}"; do
    code=$(http GET "/domains/$d/rrsets/" "$ADMIN") || continue
    [[ $code == 200 ]] || continue
    # Host names only: not the apex (offered anyway), not _service or
    # wildcard records. At most 40 per domain, to keep the list usable.
    NAMES[$d]=$(jq -r '[.[] | select(.type == "A" or .type == "AAAA" or .type == "CNAME")
                         | select(.subname != "" and (.subname | test("^[_*]") | not))]
                       | group_by(.subname) | .[:40][] | "\(.[0].subname) \(any(.[]; .type != "CNAME"))"' "$BODY" 2>/dev/null) || true
  done
}

# pick_item DOMAIN SUBNAME LABEL: one entry of pick_names' list. Uses the
# caller's KIND, ITEMS, AT and WAS: ticked if its rule is in the rules.
pick_item() {
  local tag="$1/$2" on=off
  [[ -z ${AT[$tag]:-} ]] || return 0           # offered already
  if [[ $KIND == acme ]]; then
    if has_rule "$1" "_acme-challenge${2:+.$2}" TXT true; then on=on; fi
  elif has_rule "$1" "$2" A true && has_rule "$1" "$2" AAAA true; then
    on=on
  fi
  AT[$tag]="$1$US$2"
  WAS[$tag]=$on
  ITEMS+=("$tag" "$3" "$on")
}

# pick_names acme|dyndns: the ACME or dynDNS rules as a list to tick, so
# nothing has to be typed. It offers the account's domains, the names that
# already have address records (read_names), and the names already in the
# rules; ticked means in the rules. Ticking adds, unticking removes, and
# "Other names" asks for names that aren't offered (e.g. internal hosts with
# no public record).
#   acme:   per name, allow TXT _acme-challenge.NAME (which also covers *.NAME)
#   dyndns: per name, allow its A and AAAA
# The usual ACME choice is ticked from the start: in an account with one
# domain and no ACME rule yet, that domain (one challenge record covers
# certificates for example.com and *.example.com).
pick_names() {
  local KIND=$1 d sub addr tag sel names n text title
  local -a ITEMS=() list=()
  local -A AT=() WAS=()
  read_names
  for d in "${DOMAINS[@]}"; do
    if [[ $KIND == acme ]]; then pick_item "$d" "" "$d  (and *.$d)"; else pick_item "$d" "" "$d  (the domain itself)"; fi
  done
  for d in "${DOMAINS[@]}"; do
    while read -r sub addr; do
      [[ -n $sub ]] || continue
      [[ $KIND == acme || $addr == true ]] || continue   # dynDNS: names with an address
      pick_item "$d" "$sub" "$sub.$d"
    done <<<"${NAMES[$d]:-}"
  done
  # Names already in the rules (typed earlier, or on the token already).
  while IFS=$US read -r d sub; do
    [[ -z $d ]] || pick_item "$d" "$sub" "${sub:+$sub.}$d"
  done < <(jq -r --arg k "$KIND" --arg us "$US" '
      if $k == "acme" then
        .[] | select(.perm_write and .type == "TXT" and .domain != null and ((.subname // "") | test("^_acme-challenge(\\.|$)")))
        | [.domain, (.subname | sub("^_acme-challenge\\.?"; ""))] | join($us)
      else
        [.[] | select(.perm_write and .domain != null and .subname != null and (.type == "A" or .type == "AAAA"))]
        | group_by([.domain, .subname])[] | select(length == 2) | [.[0].domain, .[0].subname] | join($us)
      end' <<<"$RULES_JSON")
  if [[ $KIND == acme && ${#DOMAINS[@]} == 1 ]] &&
     ! jq -e 'any(.[]; .type == "TXT" and ((.subname // "") | startswith("_acme-challenge")))' <<<"$RULES_JSON" >/dev/null; then
    ITEMS[2]=on                # the domain: ticked, but not in the rules until saved
  fi
  ITEMS+=(other "Other names: type them" off)

  if [[ $KIND == acme ]]; then
    title="Certificates (ACME DNS-01)"
    text="Names this token may get certificates for. Each one allows only the"$'\n'"TXT record _acme-challenge.NAME, which also covers *.NAME."
  else
    title="dynDNS"
    text="Names whose address this token may update (their A and AAAA records)."
  fi
  [[ $USE_WT != 1 ]] || text+=$'\n'"Space ticks or unticks, Enter saves."
  ui_checklist "$title" "$text" sel Save "${ITEMS[@]}" || return 0

  # Apply only what changed, so a deny rule at the same place is never touched.
  for tag in "${!AT[@]}"; do
    IFS=$US read -r d sub <<<"${AT[$tag]}"
    if grep -qxF -- "$tag" <<<"$sel"; then
      [[ ${WAS[$tag]} == off ]] || continue
      if [[ $KIND == acme ]]; then
        add_rule "$d" "_acme-challenge${sub:+.$sub}" TXT true || ui_note "$LAST_ERROR"
      else
        { add_rule "$d" "$sub" A true && add_rule "$d" "$sub" AAAA true; } || ui_note "$LAST_ERROR"
      fi
    elif [[ ${WAS[$tag]} == on ]]; then
      if [[ $KIND == acme ]]; then
        del_rule "$d" "_acme-challenge${sub:+.$sub}" TXT
      else
        del_rule "$d" "$sub" A; del_rule "$d" "$sub" AAAA
      fi
    fi
  done
  if grep -qxF other <<<"$sel"; then
    ui_input "$title" "Full names, separated by spaces, e.g."$'\n'"$([[ $KIND == acme ]] && echo 'host.example.com *.lab.example.com' || echo 'home.example.dedyn.io')" names
    read -ra list <<<"${names//\'/}"   # read -a: no glob expansion, * stays literal
    for n in "${list[@]}"; do resolve_rule "$KIND:$n" || ui_note "Skipped '$n': $LAST_ERROR"; done
  fi
}

# rules_text [rows]: the rules as a table for the menu, in RULES_JSON's
# order (menu_rules keeps it sorted like deSEC matches: most specific
# first), the default rule last. For an existing token, rules it doesn't
# have yet are marked "new". At most 10 rows (Remove rules lists them all),
# long names shortened with "..". With "rows": just one line per rule, all
# of them, for the Remove rules list.
rules_text() {
  local old=null rows=false
  [[ ${1:-} != rows ]] || rows=true
  [[ -z $ID ]] || old=$(jq -c '[.[] | select((.domain==null and .subname==null and .type==null) | not)]' <<<"$POL_FINAL")
  jq -r --argjson old "$old" --argjson dw "$DEFAULT_WRITE" --argjson only "$rows" "$JQLIB"'
    def cut($n): if length > $n then .[0:$n-2] + ".." else . end;
    def pad($n): . + ((" " * ($n - length)) // "");
    def w: if . then "allow" else "deny" end;
    [ .[] | . as $r
      | {w: (.perm_write | w), d: ((.domain // "*") | cut(24)), n: (sub_disp | cut(26)), t: (.type // "*"),
         new: ($old != null and ([$old[] | select(.domain==$r.domain and .subname==$r.subname and .type==$r.type and .perm_write==$r.perm_write)] | length == 0))} ] as $rows
    | ([$rows[].d | length] + [6] | max) as $wd
    | ([$rows[].n | length] + [4] | max) as $wn
    | ([$rows[].t | length] + [4] | max) as $wt
    | def row: "  " + (.w | pad(5)) + "  " + (.d | pad($wd)) + "  " + (.n | pad($wn)) + "  " + (.t | pad($wt)) + (if .new then "  new" else "" end);
    if $only then $rows[] | row | sub("^ +"; "") else
      (if ($rows | length) > 0 then ["  write  " + ("domain" | pad($wd)) + "  " + ("name" | pad($wn)) + "  type"] else [] end)
      + [$rows[:10][] | row]
      + (if ($rows | length) > 10 then ["  ... and \(($rows | length) - 10) more (Remove rules lists them all)"] else [] end)
      + ["  " + ($dw | w | pad(5)) + "  everything else (the default rule)"]
      | .[] end | sub(" +$"; "")' <<<"$RULES_JSON"
}

# remove_rules: tick the rules to drop, in the same order as the table.
remove_rules() {
  local sel r i=0
  local -a items=()
  while IFS= read -r r; do items+=("$i" "$r" off); i=$((i + 1)); done < <(rules_text rows)
  [[ $i -gt 0 ]] || return 0
  ui_checklist "Remove rules" "Tick the rules to remove$([[ $USE_WT == 1 ]] && printf ' (Space), then Remove')."$'\n'"Columns: write, domain, name, type (* = any, @ = the domain itself)." sel Remove "${items[@]}" || return 0
  [[ -n $sel ]] || return 0
  RULES_JSON=$(jq -c --argjson del "$(jq -Rn '[inputs | select(. != "") | tonumber]' <<<"$sel")" \
    '[to_entries[] | select(.key as $k | $del | index($k) | not) | .value]' <<<"$RULES_JSON")
}

# menu_rules: build the rules interactively. Cancel (Esc) stops the run:
# nothing has been changed at that point.
menu_rules() {
  local c text s t w gone
  local -a items
  MENU=1
  # An existing token: start from its policies, so the table is complete.
  if [[ -n $ID ]]; then
    RULES_JSON=$(jq -c '[.[] | select((.domain==null and .subname==null and .type==null) | not) | {domain, subname, type, perm_write}]' <<<"$POL_FINAL")
    if [[ $DEFAULT_GIVEN == 0 ]]; then
      DEFAULT_WRITE=$(jq -r '[.[] | select(.domain==null and .subname==null and .type==null) | .perm_write][0] // false' <<<"$POL_FINAL")
    fi
    PRUNE=1
  fi
  while :; do
    # Kept in table order, so Remove rules lists them the same way.
    RULES_JSON=$(jq -c 'sort_by([.domain == null, .subname == null, .type == null, .domain, .subname, .type])' <<<"$RULES_JSON")
    text="Rules that will be on '$NAME' (the most specific match wins):"$'\n\n'"$(rules_text)"$'\n\n'
    if [[ -n $ID && $(jq length <<<"$POL_FINAL") == 0 ]]; then
      text+="It has no rules now, so it can write every record. Applying limits it to this list."$'\n'
    elif [[ -n $ID ]]; then
      gone=$(jq -r --argjson r "$RULES_JSON" '[.[] | select((.domain==null and .subname==null and .type==null) | not)
               | . as $p | select([$r[] | select(.domain==$p.domain and .subname==$p.subname and .type==$p.type)] | length == 0)] | length' <<<"$POL_FINAL")
      [[ $gone == 0 ]] || text+="Applying also removes $gone of its current rules (no longer in this list)."$'\n'
    fi
    text+="Pick a change, or Apply."
    items=(
      acme   "Certificates (ACME DNS-01): pick the names"
      dyndns "dynDNS (A and AAAA): pick the names"
      custom "Custom rule: domain / name / type, allow or deny"
      domain "Whole domain: every record (full control)"
    )
    [[ $(jq length <<<"$RULES_JSON") == 0 ]] || items+=(remove "Remove rules")
    items+=(
      default "Default rule: allow or deny everything else"
      done    "Apply these rules"
    )
    ui_menu "Rules for '$NAME'" "$text" c "${items[@]}" || die "cancelled; nothing was changed"
    case $c in
      acme | dyndns) pick_names "$c" ;;
      domain)
        pick_domain || continue
        # Full control is rarely what a token needs: say what it means, default No.
        if ui_yesno "Every record of $PICKED lets the token create, change and delete ANY record there: website (A/AAAA), mail (MX), verification TXT, everything. If its secret leaks, your site and mail can be redirected."$'\n\n'"Meant for tools that manage the whole zone (Terraform, external-dns). For certificates use ACME, for a home IP dynDNS, for one name or one record type a custom rule."$'\n\n'"Allow every record of $PICKED?" no; then
          add_rule "$PICKED" "~" "~" true || ui_note "$LAST_ERROR"
        fi ;;
      custom)
        pick_domain any || continue
        ui_input "Record name" "Record name inside it: empty or * = any, @ = the domain itself, e.g. www" s
        s=${s:-*}
        ui_input "Record type" "Record type: empty or * = any, e.g. A, AAAA, TXT" t
        t=${t:-*}
        if ui_yesno "Allow or deny writes to ${PICKED/#\~/*}/$s/$t?" yes Allow Deny; then w=allow; else w=deny; fi
        resolve_rule "$w:${PICKED/#\~/*}/$s/$t" || ui_note "That rule was refused: $LAST_ERROR" ;;
      remove) remove_rules ;;
      default)
        if ui_yesno "The default rule decides every record no other rule covers."$'\n\n'"Deny:  only what the rules allow is writable. The rules are an"$'\n'"       allow-list. The safe choice."$'\n\n'"Allow: everything is writable except what the rules deny. The"$'\n'"       rules are a block-list, and domains you add later are"$'\n'"       writable too." \
          "$([[ $DEFAULT_WRITE == true ]] && echo no || echo yes)" Deny Allow; then DEFAULT_WRITE=false; else DEFAULT_WRITE=true; fi ;;
      done) break ;;
    esac
  done
  if [[ $(jq length <<<"$RULES_JSON") == 0 && $DEFAULT_WRITE == false ]]; then
    confirm "No write rules: '$NAME' will only be able to read. OK?" || die "nothing to do"
  fi
}

step_rules() {
  local r
  step "4/6  What it may write"
  if [[ ${#RAW_RULES[@]} -eq 0 && $READ_ONLY == 0 ]]; then
    menu_rules                 # only reachable with a terminal (check_args)
  else
    for r in "${RAW_RULES[@]}"; do resolve_rule "$r" || exit 2; done
  fi
  if [[ $AUTO_POLICY == 1 && $DEFAULT_WRITE == true ]]; then die "--auto-policy needs the default to be deny"; fi
  msg_info "records no rule covers (default */*/*): $(default_desc)"
  if [[ $(jq length <<<"$RULES_JSON") -gt 0 ]]; then msg_info "rules:"; show_policies "$RULES_JSON"; fi
}

# --- 5. Apply: token settings and policies ---------------------------------------------
# want_subnets: the --subnet values as a JSON array ("any" = no restriction),
# or "" when not given.
want_subnets() {
  local s
  [[ ${#SUBNETS[@]} -gt 0 ]] || { printf ''; return 0; }
  for s in "${SUBNETS[@]}"; do
    if [[ $s == any ]]; then printf '["0.0.0.0/0","::/0"]'; return 0; fi
  done
  jq -nc '$ARGS.positional' --args "${SUBNETS[@]}"
}

# dur_json VALUE: a duration option as JSON ("none" -> null).
dur_json() { if [[ $1 == none ]]; then printf 'null'; else jq -nc --arg v "$1" '$v'; fi; }

# ask_new_settings: with a terminal, offer the settings a new token is
# usually created with, unless they were given as options.
ask_new_settings() {
  local a
  [[ $HAVE_TTY == 1 ]] || return 0
  if [[ ${#SUBNETS[@]} -eq 0 ]]; then
    ui_input "New token: where from" "Only usable from these IPs/subnets, separated by spaces"$'\n'"(e.g. 192.0.2.10/32 2001:db8::/64). Empty = from anywhere." a
    read -ra SUBNETS <<<"$a"
  fi
  if [[ -z $MAX_UNUSED ]]; then
    ui_input "New token: expiry" "Expire after being unused for, as 'DD HH:MM:SS'"$'\n'"(e.g. 90 00:00:00 = 90 days). Empty = never." a
    MAX_UNUSED=${a:-none}
  fi
  if [[ -z $MAX_AGE ]]; then
    ui_input "New token: expiry" "Expire this long after creation, as 'DD HH:MM:SS'"$'\n'"(e.g. 365 00:00:00). Empty = never." a
    MAX_AGE=${a:-none}
  fi
  for a in "$MAX_UNUSED" "$MAX_AGE"; do
    [[ $a == none || $a =~ ^([0-9]+\ )?([0-9]+:)?([0-9]+:)?[0-9]+(\.[0-9]+)?$ ]] || die "odd duration '$a'"
  done
}

# apply_token: create the token with all its settings, or bring an existing
# one's settings in line (one PATCH with only what differs). auto_policy is
# set later, after the policies: deSEC refuses it next to an allowing default.
apply_token() {
  local body code patch='{}' subs key want flag
  step "5/6  Apply"
  subs=$(want_subnets)
  if [[ -z $ID ]]; then
    ask_new_settings
    subs=$(want_subnets)
    body=$(jq -nc --arg n "$NAME" --argjson c "$([[ $PERM_CREATE == 1 ]] && echo true || echo false)" \
      --argjson d "$([[ $PERM_DELETE == 1 ]] && echo true || echo false)" \
      --argjson ap "$([[ $AUTO_POLICY == 1 ]] && echo true || echo false)" \
      --arg subs "$subs" --arg ma "$MAX_AGE" --arg mu "$MAX_UNUSED" '
      {name:$n, perm_create_domain:$c, perm_delete_domain:$d, perm_manage_tokens:false}
      + (if $ap then {auto_policy:true} else {} end)
      + (if $subs != "" then {allowed_subnets:($subs|fromjson)} else {} end)
      + (if $ma != "" and $ma != "none" then {max_age:$ma} else {} end)
      + (if $mu != "" and $mu != "none" then {max_unused_period:$mu} else {} end)')
    if [[ $DRY == 1 ]]; then msg_plan "create token: $body"; return 0; fi
    code=$(http POST /auth/tokens/ "$ADMIN" "$body")
    [[ $code == 201 ]] || die "creating the token failed ($code): $(detail)"
    ID=$(jq -r .id "$BODY"); CREATED_ID=$ID      # cleanup deletes it if we stop before scoping
    TOKEN=$(jq -r .token "$BODY"); NEW_SECRET=$TOKEN
    TOK=$(jq -c 'del(.token)' "$BODY")
    msg_ok "token created (its secret is handed over at the end, once)"
    return 0
  fi

  # Existing token. Flags: asked for -> on. Not asked for but on -> offer to
  # turn off; perm_manage_tokens must go, the domain flags may stay.
  for flag in perm_create_domain perm_delete_domain perm_manage_tokens; do
    want=false
    [[ $flag != perm_create_domain || $PERM_CREATE != 1 ]] || want=true
    [[ $flag != perm_delete_domain || $PERM_DELETE != 1 ]] || want=true
    [[ $(jq -r ".$flag" <<<"$TOK") != "$want" ]] || continue
    if [[ $want == true ]]; then
      patch=$(jq -c --arg k "$flag" '. + {($k): true}' <<<"$patch")
    elif [[ $DRY == 1 ]] || confirm "It has $flag, which policies don't restrict. Turn it off?"; then
      patch=$(jq -c --arg k "$flag" '. + {($k): false}' <<<"$patch")
    elif [[ $flag == perm_manage_tokens ]]; then
      die "not scoping a token that can remove its own policies; turn perm_manage_tokens off (or use --yes)"
    else
      msg_warn "keeping $flag"
    fi
  done
  if [[ -n $subs ]] && [[ $(jq --argjson w "$subs" '(.allowed_subnets|sort) == ($w|sort)' <<<"$TOK") != true ]]; then
    patch=$(jq -c --argjson w "$subs" '. + {allowed_subnets:$w}' <<<"$patch")
  fi
  for key in max_age max_unused_period; do
    if [[ $key == max_age ]]; then want=$MAX_AGE; else want=$MAX_UNUSED; fi
    [[ -n $want ]] || continue
    want=$(dur_json "$want")
    if [[ $(jq -c --arg k "$key" '.[$k]' <<<"$TOK") != "$want" ]]; then
      patch=$(jq -c --arg k "$key" --argjson v "$want" '. + {($k): $v}' <<<"$patch")
    fi
  done
  if [[ $patch == '{}' ]]; then msg_ok "token settings already as wanted"; return 0; fi
  if [[ $DRY == 1 ]]; then msg_plan "change token settings: $patch"; return 0; fi
  code=$(http PATCH "/auth/tokens/$ID/" "$ADMIN" "$patch")
  [[ $code == 200 ]] || die "changing the token failed ($code): $(detail)"
  TOK=$(cat "$BODY")
  msg_ok "token settings changed: $patch"
}

# policy_api METHOD PATH-SUFFIX JSON "what": change one policy of the token,
# or with --dry-run only say what would happen. Stops on any unexpected status.
policy_api() {
  local m=$1 p=$2 data=$3 what=$4 want code
  if [[ $DRY == 1 ]]; then msg_plan "$what"; return 0; fi
  case $m in POST) want=201 ;; PATCH) want=200 ;; DELETE) want=204 ;; esac
  code=$(http "$m" "/auth/tokens/$ID/policies/rrsets/$p" "$ADMIN" "$data")
  [[ $code == "$want" ]] || die "$what failed ($code): $(detail)"
  msg_ok "$what"
}

step_policies() {
  local pol def cur r code pid what
  if [[ -n $ID ]]; then
    code=$(http GET "/auth/tokens/$ID/policies/rrsets/" "$ADMIN")
    [[ $code == 200 ]] || die "can't read policies ($code): $(detail)"
    pol=$(cat "$BODY")
  else
    pol='[]'                   # dry run of a new token
  fi

  # 1. The default policy (*,*,*): deSEC needs it before any other. Changing
  #    an existing one either way changes what the token can do outside the
  #    listed rules, so that's confirmed first.
  def=$(jq -c '[.[] | select(.domain==null and .subname==null and .type==null)][0] // empty' <<<"$pol")
  if [[ -z $def ]]; then
    policy_api POST "" "{\"domain\":null,\"subname\":null,\"type\":null,\"perm_write\":$DEFAULT_WRITE}" "add default policy (*/*/*) $(default_desc)"
  elif [[ $(jq -r .perm_write <<<"$def") != "$DEFAULT_WRITE" ]]; then
    # (Chosen in the menu already, or confirmed here.)
    if [[ $DRY == 1 || $MENU == 1 ]] || confirm "Switch the default policy (records no rule covers) to $(default_desc)?"; then
      policy_api PATCH "$(jq -r .id <<<"$def")/" "{\"perm_write\":$DEFAULT_WRITE}" "default policy (*/*/*) now $(default_desc)"
    else
      die "leaving the default policy as it is; nothing else changed"
    fi
  else
    msg_ok "default policy (*/*/*) already $(default_desc)"
  fi

  # 2. Each rule: create it, flip it, or leave it.
  while read -r r; do
    what=$(jq -r "$JQLIB"'"\(if .perm_write then "allow" else "deny" end) \(pol_label)"' <<<"$r")
    cur=$(jq -c --argjson r "$r" '[.[] | select(.domain==$r.domain and .subname==$r.subname and .type==$r.type)][0] // empty' <<<"$pol")
    if [[ -z $cur ]]; then
      policy_api POST "" "$r" "$what"
    elif [[ $(jq -r .perm_write <<<"$cur") != "$(jq -r .perm_write <<<"$r")" ]]; then
      policy_api PATCH "$(jq -r .id <<<"$cur")/" "{\"perm_write\":$(jq -r .perm_write <<<"$r")}" "$what (was the opposite)"
    else
      msg_ok "already: $what"
    fi
  done < <(jq -c '.[]' <<<"$RULES_JSON")

  # 3. Policies that aren't in the rules: deleted with --prune. Otherwise
  #    only allowing ones are worth a warning (an extra deny takes nothing away
  #    from what you asked for, unless it shadows a rule, which is caught in
  #    the test).
  while read -r pid what; do
    [[ -n $pid ]] || continue
    if [[ $PRUNE == 1 ]]; then
      policy_api DELETE "$pid/" "" "remove policy not listed: $what"
    elif [[ $what == allow* ]]; then
      msg_warn "it may also write $what (not in the rules; keep it, or run again with --prune)"
    fi
  done < <(jq -r --argjson r "$RULES_JSON" "$JQLIB"'
             .[] | select((.domain==null and .subname==null and .type==null) | not)
             | . as $p | select([$r[] | select(.domain==$p.domain and .subname==$p.subname and .type==$p.type)] | length == 0)
             | "\(.id) \(if .perm_write then "allow" else "deny" end) \(pol_label)"' <<<"$pol")

  # 4. auto_policy, now that the default is in place.
  if [[ $AUTO_POLICY == 1 ]] && [[ $(jq -r '.auto_policy // false' <<<"$TOK") != true ]]; then
    if [[ $DRY == 1 ]]; then msg_plan "turn on auto_policy"
    else
      code=$(http PATCH "/auth/tokens/$ID/" "$ADMIN" '{"auto_policy":true}')
      [[ $code == 200 ]] || die "turning on auto_policy failed ($code): $(detail)"
      msg_ok "auto_policy on"
    fi
  fi

  if [[ $DRY == 1 ]]; then
    printf '\n%sDry run%s: nothing was changed.\n' "$BD" "$CL"
    exit 0
  fi
  SCOPED=1                     # from here on cleanup keeps a token we created
  code=$(http GET "/auth/tokens/$ID/policies/rrsets/" "$ADMIN")
  [[ $code == 200 ]] || die "can't read the policies back ($code): $(detail)"
  POL_FINAL=$(cat "$BODY")
  msg_info "now:"; show_policies "$POL_FINAL"
}

# --- 6. Test ------------------------------------------------------------------------
# Proof instead of trust. From the token's final policies we compute test
# cases, each a concrete record plus whether deSEC SHOULD allow writing it:
#   - one per policy: its domain, subname and type, with a random test name
#     for "any subname", TXT for "any type", the first listed domain for
#     "any domain"
#   - one random name in EVERY domain of the account (catches a missing or
#     wrong default anywhere; one write per domain, and the write limit is
#     per domain)
# "Should" comes from deSEC's own matching rule (allowed() in JQLIB), so deny
# rules, defaults and overlaps are all checked the same way.
# Then, with the token's OWN secret:
#   - records that already exist are skipped (never touch live data)
#   - should-allow: created in ONE bulk request per domain, deleted in one
#     (rate limits); if the bulk write is refused, one by one to find which
#   - should-deny: tried one by one, must get 403; one that slips through is
#     deleted again with the admin token, and the test fails
# Types without a harmless test value (only TXT, A, AAAA have one) are skipped.
test_value() {
  case $1 in
    TXT)  printf '%s' '"\"desec-token test\""' ;;
    A)    printf '%s' '"192.0.2.1"' ;;      # TEST-NET-1, documentation range
    AAAA) printf '%s' '"2001:db8::1"' ;;    # documentation range
    *)    printf '' ;;
  esac
}
# Field separator for internal lists: ASCII unit separator, NOT a tab. Bash's
# read collapses repeated whitespace separators, so an empty field (the apex
# subname "") would silently shift the others with tabs.
US=$'\x1f'
rr_path() { printf '/domains/%s/rrsets/%s/%s/' "$1" "${2:-@}" "$3"; }   # rr_path DOMAIN SUBNAME TYPE
show_rr() { printf '%s %s' "$3" "${2:+$2.}$1"; }                         # show_rr DOMAIN SUBNAME TYPE

# ensure_token_secret: the token's own secret, for the test. A token we just
# created has it already. For an existing one it must come from you: deSEC
# shows a secret only once, when the token is created, and nothing (not even
# the admin token) can read it back. Without it the test is skipped
# (returns 1); the rules are in place by then either way.
ensure_token_secret() {
  local before after code
  [[ -z $TOKEN ]] || return 0
  # last_used changes on every use, so comparing it before and after the
  # check tells us whether the pasted secret really belongs to '$NAME'.
  before=$(jq -r '.last_used // ""' <<<"$TOK")
  if [[ -n ${DESEC_TOKEN:-} ]]; then
    use_env_secret "$DESEC_TOKEN" TOKEN /domains/ DESEC_TOKEN
  else
    ask_secret "secret of '$NAME'" TOKEN /domains/ \
      "The rules are applied. To test them, the tool needs the secret of '$NAME'."$'\n'"deSEC shows a token's secret only once, when the token is created, so it can't be read back: paste it from where it was saved then."$'\n\n'"Don't have it? Leave this empty to skip the test." || {
      msg_warn "test skipped: the rules are applied, but not tested"
      msg_info "to test later: run the same command again, with the secret at hand (nothing else changes)"
      msg_info "secret lost? Give the tool a new token name: it creates the token and hands its secret over once, at the end"
      return 1
    }
  fi
  sleep 1
  code=$(http GET "/auth/tokens/$ID/" "$ADMIN")
  after=$(jq -r '.last_used // ""' "$BODY")
  if [[ -n $after && $after != "$before" ]]; then
    msg_ok "the secret belongs to '$NAME' (its last-used time moved)"
  else
    msg_warn "couldn't confirm the secret belongs to '$NAME' (its last-used time didn't move); a wrong token will fail the tests"
  fi
}

step_test() {
  local cases d s t exp code v body rec
  local -A allow_body=()       # domain -> JSON array of test RRsets that should be writable
  local -A allow_list=()       # domain -> "sub<TAB>type" lines, for messages
  step "6/6  Test with the token's own secret"
  if [[ $TEST == 0 ]]; then msg_info "skipped (--no-test)"; return 0; fi
  ensure_token_secret || return 0

  cases=$(jq -c --arg r "$RAND" "$JQLIB"'
    . as $pol
    | ([.[] | .domain | select(. != null)] | first // $ARGS.positional[0]) as $dom
    | [ .[] | select((.domain==null and .subname==null and .type==null) | not)
        | {domain: (.domain // $dom), subname: (.subname // ("desec-token-test-" + $r)), type: (.type // "TXT")} ]
    | . + ($ARGS.positional | map({domain: ., subname: ("desec-token-probe-" + $r), type: "TXT"}))
    | unique_by([.domain, .subname, .type])
    | map(. as $c | . + {expect: ($pol | allowed($c.domain; $c.subname; $c.type))})' --args "${DOMAINS[@]}" <<<"$POL_FINAL")

  while IFS=$US read -r d s t exp; do
    v=$(test_value "$t")
    if [[ -z $v ]]; then msg_info "$(show_rr "$d" "$s" "$t"): no harmless test value for $t; not tested"; continue; fi
    code=$(http GET "$(rr_path "$d" "$s" "$t")" "$TOKEN")
    if [[ $code == 200 ]]; then
      msg_warn "$(show_rr "$d" "$s" "$t") exists already; not touching it, so not tested"; continue
    fi
    rec=$(jq -nc --arg s "$s" --arg t "$t" --argjson ttl "$(min_ttl "$d")" --argjson v "[$v]" '{subname:$s, type:$t, ttl:$ttl, records:$v}')
    if [[ $exp == true ]]; then
      allow_body[$d]=$(jq -c --argjson x "$rec" '. + [$x]' <<<"${allow_body[$d]:-[]}")
      allow_list[$d]+="$s$US$t"$'\n'
    else
      # Should be refused: one by one, every one must get 403.
      pace
      code=$(http POST "/domains/$d/rrsets/" "$TOKEN" "$rec")
      TESTED=$((TESTED + 1))
      if [[ $code == 403 ]]; then
        msg_ok "refused as it should: $(show_rr "$d" "$s" "$t") (403)"
      else
        msg_error "NOT refused: $(show_rr "$d" "$s" "$t") ($code): the policies don't do what they say"; FAIL=1
        if [[ $code == 201 ]]; then pace; (http DELETE "$(rr_path "$d" "$s" "$t")" "$ADMIN" >/dev/null) || true; fi
      fi
    fi
  done < <(jq -r --arg us "$US" '.[] | [.domain, .subname, .type, (.expect|tostring)] | join($us)' <<<"$cases")

  # Should be allowed: in bulk, per domain.
  for d in "${!allow_body[@]}"; do
    body=${allow_body[$d]}
    pace
    code=$(http POST "/domains/$d/rrsets/" "$TOKEN" "$body")
    if [[ $code == 201 ]]; then
      while IFS=$US read -r s t; do [[ -z $t ]] || { msg_ok "may write $(show_rr "$d" "$s" "$t")"; TESTED=$((TESTED + 1)); }; done <<<"${allow_list[$d]}"
      pace
      code=$(http PATCH "/domains/$d/rrsets/" "$TOKEN" "$(jq -c 'map({subname, type, records: []})' <<<"$body")")
      if [[ $code == 200 ]]; then
        msg_ok "may delete them again ($d)"
      else
        msg_error "wrote test records in $d but couldn't delete them ($code: $(detail)); delete these in the web interface:"; FAIL=1
        while IFS=$US read -r s t; do [[ -z $t ]] || msg_error "  $(show_rr "$d" "$s" "$t")"; done <<<"${allow_list[$d]}"
      fi
    else
      msg_warn "bulk write in $d refused ($code); trying one by one to find which"
      while IFS=$US read -r s t; do
        [[ -n $t ]] || continue
        rec=$(jq -c --arg s "$s" --arg t "$t" '.[] | select(.subname==$s and .type==$t)' <<<"$body")
        pace
        code=$(http POST "/domains/$d/rrsets/" "$TOKEN" "$rec")
        TESTED=$((TESTED + 1))
        if [[ $code == 201 ]]; then
          msg_ok "may write $(show_rr "$d" "$s" "$t")"
          pace
          code=$(http DELETE "$(rr_path "$d" "$s" "$t")" "$TOKEN")
          [[ $code == 204 ]] || { msg_error "created $(show_rr "$d" "$s" "$t") but couldn't delete it ($code); delete it in the web interface"; FAIL=1; }
        else
          msg_error "can't write $(show_rr "$d" "$s" "$t") ($code): $(detail)"; FAIL=1
        fi
      done <<<"${allow_list[$d]}"
    fi
  done
  [[ $TESTED -gt 0 ]] || msg_warn "nothing could be tested"
}

# --- Finish ------------------------------------------------------------------------
# hand_over_secret: a new token's secret, exactly once. To --secret-file
# (0600, created fresh) or else straight to the terminal, never to stdout.
hand_over_secret() {
  [[ -n $NEW_SECRET ]] || return 0
  if [[ -n $SECRET_FILE ]]; then
    # umask 077 in a subshell: the file is born 0600, no window where it's
    # readable. noclobber refuses to overwrite if it appeared meanwhile.
    if (umask 077; set -o noclobber; printf '%s\n' "$NEW_SECRET" >"$SECRET_FILE"); then
      msg_ok "secret of '$NAME' written to $SECRET_FILE (0600); move it where it's needed, then delete the file"
    else
      # No other way to recover the secret: delete the token rather than
      # leave one nobody can use.
      msg_error "couldn't write $SECRET_FILE; deleting the new token (run again)"
      (http DELETE "/auth/tokens/$ID/" "$ADMIN" >/dev/null 2>&1) || true
      FAIL=1
    fi
  else
    {
      printf '\n%sSecret of the new token %s%s (shown only this once):\n\n    %s\n\n' "$BD" "'$NAME'" "$CL" "$NEW_SECRET"
      printf 'Put it in your password manager now, then clear the screen (Ctrl+L, or `clear`).\n'
    } >/dev/tty
  fi
  NEW_SECRET=""
}

finish() {
  local code msg
  hand_over_secret
  if [[ $REVOKE == 1 ]]; then
    # /auth/logout/ deletes the token used to call it: the admin token.
    code=$(http POST /auth/logout/ "$ADMIN")
    if [[ $code == 204 ]]; then msg_ok "admin token deleted"; else msg_warn "couldn't delete the admin token ($code); do it in the web interface"; fi
    ADMIN=""
  fi
  echo
  if [[ $FAIL == 0 ]]; then
    if [[ $TESTED -gt 0 ]]; then msg="behaves exactly as its policies say ($TESTED checks)"; else msg="is configured (not tested)"; fi
    printf '%sPASS%s  %s %s.\n' "$GN" "$CL" "$NAME" "$msg"
    [[ $REVOKE == 1 ]] || printf '      If the admin token was only for this, delete it now (Token Management).\n'
  else
    printf '%sFAIL%s  fix the token before putting it on any machine.\n' "$RD" "$CL"
    exit 1
  fi
}

# --- Main ---------------------------------------------------------------------------
main() {
  # mapfile, ${x,,}, associative arrays and empty "${arr[@]}" under set -u
  # need bash 4.4+. (macOS ships bash 3.2: use `brew install bash`.)
  if [[ ${BASH_VERSINFO[0]} -lt 4 || (${BASH_VERSINFO[0]} -eq 4 && ${BASH_VERSINFO[1]} -lt 4) ]]; then
    echo "desec-token: needs bash 4.4 or newer (this is $BASH_VERSION)" >&2; exit 1
  fi
  parse_args "$@"
  banner
  detect_tty
  check_args
  check_tools
  setup_work
  step_admin
  step_domains
  if [[ $SHOW == 1 && -z $NAME ]]; then show_all; exit 0; fi
  [[ -n $NAME ]] || pick_token   # no name: a terminal (check_args), so pick one
  find_token
  if [[ $SHOW == 1 ]]; then exit 0; fi
  step_rules
  apply_token
  step_policies
  step_test
  finish
}

main "$@"
