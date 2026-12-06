#!/usr/bin/env bash

# Copyright (c) 2026 abafdez
# Author: abafdez
# License: MIT | https://github.com/abafdez/homelab-scripts/raw/main/LICENSE

# =============================================================================
# Offline tests for desec-token.sh against mock_desec.py (a tiny fake of the
# deSEC API). Nothing touches the real deSEC.
#
#   tools/desec-token/test/run.sh
#
# Needs bash, curl, jq, python3 and setsid (util-linux). Each scenario gets a
# fresh mock on a random local port, and runs the tool unattended: secrets
# come from DESEC_ADMIN_TOKEN/DESEC_TOKEN, and setsid drops the controlling
# terminal so the tool can't prompt (the same as cron or CI). The rules menu
# is the exception: menu_drive.py runs the tool in a pseudo-terminal, in
# plain mode, and types the answers.
#
# The mock's accounts (fake secrets, see mock_desec.py):
#   setup-admin  perm_manage_tokens, no policies         -> the admin
#   scoped       plain token                           -> to be scoped
#   risky        perm_manage_tokens                      -> must be turned off
#   other        plain token                             -> "wrong secret" case
# The mock answers the 2nd RRset write with 429 (Retry-After 1 s, or the
# value given to fresh), so the waiting and the stop-and-rerun paths run too.
# =============================================================================

set -uo pipefail   # no -e: failing commands are what we test

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
TOOL=$HERE/../desec-token.sh
ADMIN=ADMINadmin1234567890abcdefgh
SCOPED=SCOPEDscoped34567890abcdefg
RISKY=RISKYrisky234567890abcdefghi
OTHER=OTHERother234567890abcdefghi

TMP=$(mktemp -d)
MOCK_PID=""
trap 'kill "$MOCK_PID" 2>/dev/null; rm -rf "$TMP"' EXIT
PASSED=0 FAILED=0

# fresh [RETRY_AFTER]: (re)start the mock with its initial state on a free port.
fresh() {
  [[ -z $MOCK_PID ]] || { kill "$MOCK_PID" 2>/dev/null; wait "$MOCK_PID" 2>/dev/null; }
  PORT=$((20000 + RANDOM % 20000))
  python3 -I "$HERE/mock_desec.py" "$PORT" "${1:-1}" 2>/dev/null &
  MOCK_PID=$!
  for _ in $(seq 50); do curl -s -o /dev/null "http://127.0.0.1:$PORT/" && return 0; sleep 0.1; done
  echo "mock didn't start" >&2; exit 1
}

# tool [ENV=VALUE...] -- ARGS...: run desec-token.sh unattended; output in $OUT, status in $RC.
tool() {
  local -a env=()
  while [[ $1 != -- ]]; do env+=("$1"); shift; done; shift
  OUT=$(env NO_COLOR=1 DESEC_API="http://127.0.0.1:$PORT/api/v1" DESEC_ADMIN_TOKEN=$ADMIN "${env[@]}" \
    setsid -w bash "$TOOL" "$@" </dev/null 2>&1)
  RC=$?
}

# menu ARGS... -- PROMPT ANSWER...: the tool with a terminal (a pseudo-terminal
# from menu_drive.py, which answers its prompts), in plain mode.
# MENU_TOKEN="" leaves the token's secret out, so it's asked for.
menu() {
  local -a args=()
  while [[ $1 != -- ]]; do args+=("$1"); shift; done; shift
  OUT=$(env NO_COLOR=1 DESEC_API="http://127.0.0.1:$PORT/api/v1" DESEC_ADMIN_TOKEN=$ADMIN DESEC_TOKEN=${MENU_TOKEN-$SCOPED} \
    python3 -I "$HERE/menu_drive.py" "$TOOL" --plain "${args[@]}" -- "$@" 2>&1)
  RC=$?
}

# check "description" CONDITION...: one test line.
check() {
  local what=$1; shift
  if "$@"; then PASSED=$((PASSED + 1)); printf '  ok    %s\n' "$what"
  else FAILED=$((FAILED + 1)); printf '  FAIL  %s\n' "$what"; printf '%s\n' "$OUT" | tail -n 12 | sed 's/^/        | /'; fi
}
has()    { grep -qF -- "$1" <<<"$OUT"; }
hasnt()  { ! grep -qF -- "$1" <<<"$OUT"; }
rc_is()  { [[ $RC == "$1" ]]; }

echo "== ACME shortcut on an existing token, then run again"
fresh
tool DESEC_TOKEN=$SCOPED -- --acme host-a.acme.example.org --acme '*.app.acme.example.org' scoped
check "first run passes"                 rc_is 0
check "adds the default deny policy"     has "add default policy (*/*/*) deny: only what the rules allow"
check "zone found from the name"         has "allow acme.example.org/_acme-challenge.app/TXT"
check "survives the 429"                 has "rate-limited"
check "writes in bulk"                   has "may delete them again (acme.example.org)"
check "random name refused"              has "refused as it should: TXT desec-token-probe-"
check "never prints the secret"          hasnt "$SCOPED"
tool DESEC_TOKEN=$SCOPED -- --acme host-a.acme.example.org --acme '*.app.acme.example.org' scoped
check "second run passes"                rc_is 0
check "second run changes nothing"       has "default policy (*/*/*) already deny"
check "  ...rules already there"         has "already: allow acme.example.org/_acme-challenge.host-a/TXT"
check "  ...settings untouched"          has "token settings already as wanted"
tool DESEC_TOKEN=$SCOPED -- -z acme.example.org --acme host-a scoped
check "-z: names relative to the zone"   has "already: allow acme.example.org/_acme-challenge.host-a/TXT"
check "  ...warns about the other rule"  has "it may also write allow acme.example.org/_acme-challenge.app/TXT"
tool DESEC_TOKEN=$SCOPED -- -z acme.example.org --acme host-a --prune scoped
check "--prune removes it"               has "remove policy not listed: allow acme.example.org/_acme-challenge.app/TXT"

echo "== generic rules: whole domain with denies, a type everywhere"
fresh
tool DESEC_TOKEN=$SCOPED -- --allow example.dedyn.io --deny example.dedyn.io/@/NS --deny example.dedyn.io/www/TXT --allow '*/*/A' scoped
check "passes"                           rc_is 0
check "whole domain allowed"             has "allow example.dedyn.io/*/*"
check "A in every domain"                has "allow */*/A"
check "deny tested and refused"          has "refused as it should: TXT www.example.dedyn.io"
check "NS has no test value"             has "no harmless test value for NS"
check "A tested in a domain"             has "may write A desec-token-test-"
check "other domain still refused"       has "refused as it should: TXT desec-token-probe-"

echo "== dyndns shortcut and allow-by-default"
fresh
tool DESEC_TOKEN=$SCOPED -- --dyndns home.example.dedyn.io scoped
check "A and AAAA allowed"               has "may write AAAA home.example.dedyn.io"
fresh
tool DESEC_TOKEN=$SCOPED -- --dyndns example.dedyn.io scoped
check "apex (empty subname) works"      has "may write A example.dedyn.io"
check "  ...shown as @"                  has "allow example.dedyn.io/@/A"
fresh
tool DESEC_TOKEN=$SCOPED -- --default allow --deny acme.example.org scoped
check "allow-by-default passes"          rc_is 0
check "  ...random name writable"        has "may write TXT desec-token-probe-"
check "  ...denied domain refused"       has "refused as it should: TXT desec-token-test-"

echo "== wrong secret for the test is caught"
fresh
tool DESEC_TOKEN=$OTHER -- --acme host-a.acme.example.org scoped
check "fails"                            rc_is 1
check "says the policies don't hold"     has "NOT refused"

echo "== dry run changes nothing"
fresh
tool -- --acme host-a.acme.example.org --dry-run scoped
check "passes"                           rc_is 0
check "plans the default policy"         has "would: add default policy"
tool DESEC_TOKEN=$SCOPED -- --acme host-a.acme.example.org scoped
check "real run afterwards still adds it" has "add default policy (*/*/*) deny: only what the rules allow"

echo "== token flags and settings"
fresh
tool -- --acme host-b.acme.example.org --no-test risky
check "perm_manage_tokens without --yes: refused" rc_is 1
tool -- --acme host-b.acme.example.org --no-test --yes risky
check "with --yes: turned off"           has '"perm_manage_tokens":false'
check "  ...passes untested"             has "is configured (not tested)"
tool -- --read-only --no-test --subnet 192.0.2.0/24 --max-unused '90 00:00:00' scoped
check "settings changed on an existing token" has '"allowed_subnets":["192.0.2.0/24"]'
tool -- --read-only --no-test --subnet 192.0.2.0/24 --max-unused '90 00:00:00' scoped
check "  ...second run leaves them"      has "token settings already as wanted"
tool -- --read-only --no-test --subnet any --max-unused none scoped
check "  ...and resets them"             has '"max_unused_period":null'
tool -- --allow '*/*/*' scoped
check "*/*/* as a rule refused"          has "use --default allow|deny"
tool -- --default allow --auto-policy --read-only scoped
check "--auto-policy with allow default refused" rc_is 2
tool -- --allow acme.example.org --deny acme.example.org scoped
check "allow and deny of the same refused" has "both allow and deny"

echo "== --create"
fresh
tool -- --acme caddy.acme.example.org --create caddy
check "no terminal, no --secret-file: refused up front" rc_is 2
tool -- --acme caddy.acme.example.org --create --perm-create-domain --auto-policy --secret-file "$TMP/caddy.secret" --subnet 192.0.2.10/32 caddy
check "passes"                           rc_is 0
check "auto_policy made the default"     has "default policy (*/*/*) already deny"
check "secret file exists"               test -s "$TMP/caddy.secret"
check "secret file is 0600"              test "$(stat -c %a "$TMP/caddy.secret")" = 600
check "secret not on stdout"             hasnt "$(cat "$TMP/caddy.secret")"
tool -- --acme x.acme.example.org --create --secret-file "$TMP/caddy.secret" caddy2
check "existing --secret-file refused"   rc_is 2

echo "== --show"
fresh
tool -- --show
check "lists tokens"                     has "risky"
check "  ...flags the risky one"         has "perm_manage_tokens"
check "  ...hides owner email"           hasnt "someone@example.com"
tool -- --show scoped
check "one token: warns it's unscoped"   has "no policies: it can write EVERY record"

echo "== bad input"
fresh
tool -- --acme 'bad name.acme.example.org' scoped
check "invalid name refused"             has "is not a valid name"
tool -- --acme host.nope.example scoped
check "name outside the account refused" has "isn't in any domain of this account"
tool -- --allow nope.example/www scoped
check "unknown domain refused"           has "is not in this deSEC account"
tool -- --acme a.acme.example.org missing
check "unknown token refused"            has "no token named 'missing'"
tool DESEC_ADMIN_TOKEN=$SCOPED -- --acme a.acme.example.org scoped
check "admin without manage perm refused" has "can't manage tokens (403)"
tool -- scoped
check "no rules, no terminal: usage"     rc_is 2
tool -- scoped host-a
check "old positional names refused"     has "unexpected argument"

echo "== long rate limit: stop instead of hammering"
fresh 7200
tool DESEC_TOKEN=$SCOPED -- --acme host-a.acme.example.org scoped
check "stops"                            rc_is 1
check "says how long"                    has "asks to wait 121 min"

echo "== the rules menu (plain mode, in a pseudo-terminal)"
fresh
tool DESEC_TOKEN=$SCOPED -- --acme host-a.acme.example.org --acme lab.acme.example.org scoped
# ACME: tick the domain; remove host-a; dynDNS: tick router; apply.
# (The lists: 1 acme.example.org, 2 example.dedyn.io, 3 nas, 4 www, 5 router,
# then the names in the rules; dynDNS offers only names with an address.)
menu scoped -- "number: " 1 "for Save: " 1 "for Save: " "" \
                "number: " 5 "for Remove: " 2 "for Remove: " "" \
                "number: " 2 "for Save: " 4 "for Save: " "" \
                "number: " 7
check "passes"                           rc_is 0
check "starts from the current policies" has "allow  acme.example.org  _acme-challenge.lab     TXT"
check "  ...and ticks them in the list"  has "[*] host-a.acme.example.org"
check "offers existing host names"       has "[ ] nas.acme.example.org"
check "  ...dynDNS only with an address" has "4) [*] router.example.dedyn.io"
check "the default rule is in the table" has "deny   everything else (the default rule)"
check "marks new rules"                  has "_acme-challenge         TXT   new"
check "says what goes"                   has "Applying also removes 1 of its current rules"
check "removed rule is deleted"          has "remove policy not listed: allow acme.example.org/_acme-challenge.host-a/TXT"
check "ticked dynDNS name added"         has "allow example.dedyn.io/router/AAAA"
check "kept rule untouched"              has "already: allow acme.example.org/_acme-challenge.lab/TXT"
menu scoped -- "number: " "^D"
check "cancel stops"                     has "cancelled; nothing was changed"
check "  ...with an error"               rc_is 1

echo "== no name: pick a token from the list, or a new one"
fresh
# The list, by name: 1 other, 2 risky, 3 scoped, 4 setup-admin, 5 New token.
menu -- "number: " 3 "number: " "^D"
check "lists the tokens"                 has "scoped                        last used"
check "  ...flags the risky one"         has "can manage tokens"
check "picks an existing token"          has "Token 'scoped'"
check "  ...found by its id"             has "found it"
menu -- "number: " 5 "> " caddy "number: " "^D"
check "new token: asks only for a name"  has "doesn't exist yet: will be created"
check "  ...no second 'create it?'"      hasnt "Create it?"
check "  ...cancel creates nothing"      has "cancelled; nothing was changed"

echo "== the token's secret: asked for, and may be skipped"
fresh
MENU_TOKEN="" menu --acme host-a.acme.example.org scoped -- "Enter alone skips" ""
check "passes untested"                  has "is configured (not tested)"
check "  ...says why it asks"            has "shows a token's secret only once"
check "  ...and that it's applied"       has "test skipped: the rules are applied"
fresh
MENU_TOKEN="" menu --acme host-a.acme.example.org scoped -- "Enter alone skips" "$SCOPED"
check "pasted secret: tested"            has "behaves exactly as its policies say"

echo "== a new token's secret survives a stop during the test"
fresh 7200
tool -- --acme caddy.acme.example.org --create --secret-file "$TMP/stopped.secret" caddy
check "stops (long rate limit)"          rc_is 1
check "  ...says the rules are in place" has "stopped after the new token was scoped"
check "  ...secret still handed over"    test -s "$TMP/stopped.secret"

echo "== --revoke-admin"
fresh
tool DESEC_TOKEN=$SCOPED -- --acme host-a.acme.example.org --revoke-admin scoped
check "admin token deleted"              has "admin token deleted"
tool DESEC_TOKEN=$SCOPED -- --acme host-a.acme.example.org scoped
check "  ...and no longer works"         has "not a valid deSEC secret (401)"

echo
echo "$PASSED passed, $FAILED failed"
[[ $FAILED == 0 ]]
