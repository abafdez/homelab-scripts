#!/usr/bin/env bash

# Copyright (c) 2026 abafdez
# Author: abafdez
# License: MIT | https://github.com/abafdez/homelab-scripts/raw/main/LICENSE

# =============================================================================
# Checks that a release is consistent, before you tag it and again in CI when
# the tag is pushed. Dev tooling only: hosts never fetch anything in .github/.
#
#   .github/scripts/release-check.sh <tool>/vX.Y.Z [--notes FILE]
#
# - The tag is <tool>/vX.Y.Z (SemVer), for a tool that exists, newer than
#   that tool's last tag.
# - The version in the tool's files is X.Y.Z:
#     tools/<tool>/<tool>.sh   VERSION="X.Y.Z"
#     tools/<tool>/index.html  <meta name="version" content="X.Y.Z">
#     ct/<tool>.sh             # Version: X.Y.Z
# - CHANGELOG.md has a "## <tool> X.Y.Z - YYYY-MM-DD" section with content
#   (--notes writes that section to FILE, for the GitHub release).
# - README.md and docs/<tool>.md point at refs/tags/<tool>/vX.Y.Z, not at
#   main or an older tag, wherever they link to the tool's files.
# =============================================================================

set -euo pipefail

cd "$(git rev-parse --show-toplevel)"

fail() { printf '✖ %s\n' "$*" >&2; exit 1; }
ok()   { printf '✔ %s\n' "$*"; }

tag=${1:-}
notes=""
if [[ ${2:-} == --notes ]]; then notes=${3:?--notes needs a file}; fi
[[ -n $tag ]] || fail "usage: $0 <tool>/vX.Y.Z [--notes FILE]"

semver='(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-[0-9A-Za-z.-]+)?'
[[ $tag =~ ^([a-z0-9]+(-[a-z0-9]+)*)/v${semver}$ ]] \
  || fail "tag '$tag' isn't <tool>/vX.Y.Z (lowercase tool name, SemVer)"
tool=${BASH_REMATCH[1]}
ver=${tag#*/v}

# --- version in the files -------------------------------------------------------
files=()
for f in "tools/$tool/$tool.sh" "tools/$tool/index.html" "ct/$tool.sh"; do
  [[ -f $f ]] || continue
  case $f in
    *.html) v=$(sed -n 's/.*<meta name="version" content="\([^"]*\)".*/\1/p' "$f" | head -n1) ;;
    ct/*)   v=$(sed -n 's/^# Version: *\([^[:space:]]*\).*/\1/p' "$f" | head -n1) ;;
    *)      v=$(sed -n 's/^VERSION="\([^"]*\)".*/\1/p' "$f" | head -n1) ;;
  esac
  [[ -n $v ]] || fail "$f has no version line"
  [[ $v == "$ver" ]] || fail "$f says $v, the tag says $ver"
  files+=("$f")
done
(( ${#files[@]} )) || fail "no tool '$tool' (looked for tools/$tool/$tool.sh, tools/$tool/index.html, ct/$tool.sh)"
[[ -f docs/$tool.md ]] || fail "docs/$tool.md is missing"
ok "version $ver in ${files[*]}"

# --- newer than the last tag of this tool ----------------------------------------
prev=$(git tag -l "$tool/v*" --sort=-v:refname | grep -vxF "$tag" | head -n1 || true)
if [[ -n $prev ]]; then
  pv=${prev#*/v}
  [[ $pv != "$ver" && $(printf '%s\n%s\n' "$pv" "$ver" | sort -V | tail -n1) == "$ver" ]] \
    || fail "$ver isn't newer than the last tag, $prev"
  ok "newer than $prev"
else
  ok "first release of $tool"
fi

# --- changelog -----------------------------------------------------------------
section=$(awk -v h="## $tool $ver - " '
  index($0, h) == 1 { on = 1; next }
  on && /^## /     { exit }
  on' CHANGELOG.md)
grep -qE "^## $tool $ver - [0-9]{4}-[0-9]{2}-[0-9]{2}\$" CHANGELOG.md \
  || fail "CHANGELOG.md has no '## $tool $ver - YYYY-MM-DD' heading"
[[ -n ${section//[[:space:]]/} ]] || fail "CHANGELOG.md section for $tool $ver is empty"
ok "CHANGELOG.md entry"
if [[ -n $notes ]]; then printf '%s\n' "$section" | sed '/./,$!d' >"$notes"; fi

# --- install URLs in README.md and docs/<tool>.md -------------------------------
base='https://raw.githubusercontent.com/abafdez/homelab-scripts/'
want="refs/tags/$tag"
wrong=()
for doc in README.md "docs/$tool.md"; do
  while IFS= read -r url; do
    rest=${url#"$base"}
    case $rest in
      *"/tools/$tool/"*) ref=${rest%%"/tools/$tool/"*} ;;
      *"/ct/$tool.sh"*)  ref=${rest%%"/ct/$tool.sh"*} ;;
      */tools/* | */ct/* | */install/*) continue ;;   # another tool's file
      *) [[ $doc == "docs/$tool.md" ]] || continue; ref=$rest ;;   # COMMUNITY_SCRIPTS_URL base
    esac
    [[ $ref == *"<"* ]] && continue   # a placeholder such as <branch>
    [[ $ref == "$want" ]] || wrong+=("$doc: $url")
  done < <(grep -oE "${base//./\\.}[^[:space:]\"')]+" "$doc" || true)
done
if (( ${#wrong[@]} )); then
  printf '  %s\n' "${wrong[@]}" >&2
  fail "these URLs should use $want"
fi
ok "URLs in README.md and docs/$tool.md use $want"
