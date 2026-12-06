#!/usr/bin/env bash

# Copyright (c) 2026 abafdez
# Author: abafdez
# License: MIT | https://github.com/abafdez/homelab-scripts/raw/main/LICENSE

# =============================================================================
# Repository checks: the same in CI and on your machine. Dev tooling only:
# hosts and containers never fetch anything under .github/.
#
#   .github/scripts/check.sh          # everything
#   .github/scripts/check.sh --lint   # skip the tool tests
#
# 1. Shell scripts: bash -n, and shellcheck (warnings and errors; skipped
#    with a note when it isn't installed, required in CI).
# 2. Line endings LF in the index; shell scripts committed executable.
# 3. Tests: every tools/*/test/run.sh, and every tools/*/test/*.test.mjs
#    (Node 18+). Needs what those tests need (curl, jq, python3, setsid).
# =============================================================================

set -uo pipefail

cd "$(git rev-parse --show-toplevel)" || exit 1

RD=$'\e[31m' GN=$'\e[32m' YW=$'\e[33m' CL=$'\e[0m'
[[ -t 1 ]] || RD="" GN="" YW="" CL=""
failed=0
ok()   { printf '%s✔%s %s\n' "$GN" "$CL" "$*"; }
bad()  { printf '%s✖%s %s\n' "$RD" "$CL" "$*"; failed=1; }
note() { printf '%s•%s %s\n' "$YW" "$CL" "$*"; }

# Shell scripts: *.sh, plus tracked files whose shebang names bash or sh.
shell_files=()
while IFS= read -r -d '' f; do
  [[ -f $f ]] || continue
  if [[ $f == *.sh ]] || head -n1 -- "$f" | grep -Eq '^#!.*[/ ](ba)?sh([[:space:]]|$)'; then
    shell_files+=("$f")
  fi
done < <(git ls-files -z)

# --- 1. syntax and lint -------------------------------------------------------
for f in "${shell_files[@]}"; do
  bash -n -- "$f" || bad "bash -n: $f"
done
ok "bash -n (${#shell_files[@]} scripts)"

if command -v shellcheck >/dev/null 2>&1; then
  if shellcheck --severity=warning -- "${shell_files[@]}"; then
    ok "shellcheck"
  else
    bad "shellcheck"
  fi
elif [[ -n ${CI:-} ]]; then
  bad "shellcheck is required in CI"
else
  note "shellcheck not installed: skipped (CI runs it)"
fi

# --- 2. line endings and executable bits -------------------------------------
crlf=$(git ls-files --eol | awk '$1 == "i/crlf" {print $NF}')
if [[ -n $crlf ]]; then bad "CRLF in the index: $crlf"; else ok "LF line endings"; fi

not_exec=()
for f in "${shell_files[@]}"; do
  mode=$(git ls-files -s -- "$f" | awk '{print $1}')
  [[ $mode == 100755 ]] || not_exec+=("$f")
done
if (( ${#not_exec[@]} )); then
  bad "not executable in git (git update-index --chmod=+x): ${not_exec[*]}"
else
  ok "executable bits"
fi

# --- 3. tests ------------------------------------------------------------------
if [[ ${1:-} != --lint ]]; then
  log=$(mktemp)
  trap 'rm -f "$log"' EXIT
  for t in tools/*/test/run.sh; do
    [[ -e $t ]] || continue
    if bash "$t" >"$log" 2>&1; then
      ok "test: $t"
    else
      bad "test: $t"; tail -n 40 "$log"
    fi
  done
  for t in tools/*/test/*.test.mjs; do
    [[ -e $t ]] || continue
    if node "$t" >"$log" 2>&1; then
      ok "test: $t"
    else
      bad "test: $t"; tail -n 40 "$log"
    fi
  done
fi

if (( failed )); then printf '\n%sChecks failed.%s\n' "$RD" "$CL"; exit 1; fi
printf '\n%sAll checks passed.%s\n' "$GN" "$CL"
