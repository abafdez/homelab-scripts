# desec-token: inspect, configure and test deSEC API token permissions

A standalone script for [deSEC](https://desec.io) API tokens. It shows what a token is allowed to do, and gives it exactly the permissions and settings you ask for: write access to specific records, to whole domains or to record types, plus IP restrictions and expiry. It then **proves** the result with a live test that uses the token's own secret.

It runs on any machine with bash, curl and jq. It needs no root and installs nothing.

For use by hand, the **web version** is easier: [desec-token-web.md](desec-token-web.md). This script is for terminals, scripts and CI.

## Why

- A new deSEC token can write **every record in every domain** of your account. A machine that only needs to update one record shouldn't hold that.
- deSEC narrows tokens down with *RRset policies*. deSEC's web interface makes them fiddly, and one mistake leaves a token wide open without any visible sign. The classic is forgetting the default deny policy.
- Some token flags aren't limited by policies at all. A token with *Can manage tokens* can simply delete its own policies.

## deSEC's model in short

**Token settings**

| Setting | Meaning | Option |
|---|---|---|
| allowed subnets | IPs/subnets the token may be used from (default: anywhere) | `--subnet` |
| max age | expires this long after creation | `--max-age` |
| max unused period | expires after this long without use | `--max-unused` |
| create / delete domains | may create or delete domains. **Not limited by policies** | `--perm-create-domain`, `--perm-delete-domain` |
| manage tokens | may change any token, its own policies included. **Always turned off by this tool** | – |
| auto policy | domains the token creates get a write policy for it | `--auto-policy` |

**RRset policies.** Each policy is (domain, subname, type) → write allowed or not, and an empty field means "any".
- A token with **no policies** may write everything.
- Once it has policies, the most specific match decides, in this order: `d/s/t`, `d/s/*`, `d/*/t`, `d/*/*`, `*/s/t`, `*/s/*`, `*/*/t`, `*/*/*`.
- `*/*/*` is the **default policy**. It must exist before any other, and normally denies.
- Wildcard records such as `*.app` are matched literally, not expanded.
- Policies limit **writes only**: every token can read every record.

## What it does

1. Asks for an **admin token**: one with *Can manage tokens*. A token can't be trusted to restrict itself.
2. Reads your **domains**, to check rules and split full names into domain and record name.
3. Finds the **token** by name and shows everything about it: settings, flags, policies, and warnings such as "no policies" or "manage tokens". With `--show` it stops here.
4. Collects the **rules**: from options, or from a menu that shows the complete list before anything changes.
5. **Applies** them:
   - creates the token, or fixes its settings;
   - adds or changes the default policy;
   - creates or flips each rule;
   - reports other policies, or deletes them with `--prune` (the menu deletes the ones you removed from its list).
6. **Tests** the result with the token's own secret.
   - For every policy, it tries a harmless test record and expects exactly what deSEC's matching rule says.
   - It also tries a random name in every domain of the account.
   - Should-allow records are created and deleted again; should-deny ones must be refused.
   - Records that already exist are never touched.

Running it again is safe. It only changes what differs, so a second run with the same options changes nothing.

## Prerequisites

- `bash` 4.4 or newer, `curl` and `jq`, on Linux or WSL. macOS needs a newer bash (`brew install bash`). `whiptail` is optional: dialogs when it's there, line prompts when not.
- An **admin token** with *Can manage tokens*. The best is a temporary one, deleted afterwards (`--revoke-admin` does that).
- The **domains** you write rules for, already in your deSEC account.
- Firewall: TCP 443 out to `desec.io`, plus `raw.githubusercontent.com` if you run the script straight from GitHub.

## Values to supply

| Value | How | Notes |
|---|---|---|
| admin secret | hidden prompt, or `DESEC_ADMIN_TOKEN` | needs *Can manage tokens* |
| token name | argument, or picked from a list | as in deSEC's Token Management. Without a name, the tool lists the account's tokens to choose from, plus "New token". A new name creates the token (after asking, or with `--create`) |
| rules | options below, or the menu | at least one, or `--read-only` |
| the token's own secret | hidden prompt, or `DESEC_TOKEN` | only for the test, and only for an existing token (a new one's secret is already known). deSEC shows a secret only once, when the token is created, so the tool can't read it back: it comes from wherever you saved it. Don't have it? Leave the prompt empty to skip the test |

A secret is never shown back in full. You only see its length and last 4 characters, to compare with your password manager. A token ID (UUID) pasted by mistake is recognised and refused. Prompts read from the terminal, so they also work when the script is run with `bash -c "$(curl ...)"`. Environment variables are for scripts; a prompt keeps the secret out of your shell history.

## Rules: what the token may write

| Option | Becomes | Example |
|---|---|---|
| `--allow DOMAIN[/SUBNAME[/TYPE]]` | that policy, write allowed | `example.com` (whole domain), `example.com/www/A`, `example.com/*/TXT`, `'*/*/A'` (A records in every domain) |
| `--deny DOMAIN[/SUBNAME[/TYPE]]` | that policy, write denied: carves an exception out of a wider allow | `example.com/@/NS` |
| `--acme NAME` | `TXT _acme-challenge.<NAME>`, for ACME DNS-01 certificates | `host.example.com`, `'*.example.com'` (same record as `example.com`) |
| `--dyndns NAME` | `A` and `AAAA` at NAME | `home.example.dedyn.io` |
| `--default deny\|allow` | the `*/*/*` policy: what happens to records **no rule covers**. `deny` (the default): only what the rules allow is writable, so the rules are an allow-list. `allow`: everything is writable except what the rules deny, so the rules are a block-list, and domains you add later are writable too | `--default allow --deny example.com/@/NS` protects only the delegation |
| `--read-only` | no write rules, on purpose | a token that only reads |
| `--prune` | deletes existing policies that aren't listed | |
| `-z ZONE` | read `--acme`/`--dyndns` names relative to ZONE | `-z example.com --acme host` |

In `DOMAIN/SUBNAME/TYPE`, a `*` or a missing part means "any", and `@` is the domain itself (the apex). Quote anything containing `*` so the shell leaves it alone.

`--acme`/`--dyndns` names are full names. The domain is the longest one in your account they end in, unless `-z` says otherwise.

ACME with a delegated challenge zone (a CNAME from `_acme-challenge.host.example.com` to `_acme-challenge.host.acme.example.com`, where only `acme.example.com` is in deSEC): use the target names, e.g. `--acme host.acme.example.com`, or `-z acme.example.com --acme host`.

The test can write harmless values for `TXT`, `A` and `AAAA`. Policies for other types are set, but not tested.

## Usage

Interactive: it lists your tokens to pick one (or "New token"), then offers a menu of rules. For a new token, it also asks for allowed IPs and expiry.

The rules menu shows a table at the top: the rules that will be on the token, most specific first, as deSEC matches them. The last row is the default rule, which decides everything else. For an existing token the table starts from its current policies. A rule it doesn't have yet is marked `new`, and a line says how many current ones you've removed. What the table shows is exactly what gets applied.

```
  write  domain            name                    type
  allow  example.com       _acme-challenge         TXT   new
  allow  example.com       _acme-challenge.host-a  TXT
  deny   everything else (the default rule)
```

Below the table, the menu lists what you can do:
- **Certificates (ACME DNS-01)** and **dynDNS**: a list of names to tick, so you don't have to type them. It offers your domains, the host names that already have records (`A`, `AAAA`, or `CNAME` for ACME), and the names already in the rules, which come ticked. Ticking adds a name and unticking removes it. **Other names** lets you type names that aren't offered, such as internal hosts with no public record. For ACME, a domain stands for itself and its wildcard: `example.com` covers certificates for `example.com` and `*.example.com`. In an account with one domain and no ACME rule yet, that domain comes ticked.
- **Custom rule**: any domain / name / type, allow or deny.
- **Whole domain**: every record of a domain. That's full control over the zone, for tools like Terraform or external-dns. It warns first and defaults to No.
- **Remove rules**: tick the rules to drop.
- **Default rule**: deny everything else (the rules are an allow-list), or allow it (the rules are a block-list).
- **Apply these rules**.

Looking up existing host names takes one read per domain, and it's skipped in accounts with more than 10 domains (there, type the names under Other names).

With `whiptail` installed (Debian and Ubuntu usually have it, or `apt install whiptail`), the questions are full-screen dialogs, the community-scripts look:
- Arrow keys and Enter choose. In a list to tick, Space ticks or unticks.
- Tab moves between the field and the buttons.
- Cancel stops the run before anything changes. In a list to tick, Cancel goes back without changing the rules.

Without whiptail, or with `--plain`, the same questions are plain line prompts. Lists to tick show `[*]`/`[ ]`: type the numbers to switch, then Enter. Progress is printed as coloured lines either way, with a spinner while it waits for deSEC.

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/abafdez/homelab-scripts/refs/tags/desec-token/v2.0.0/tools/desec-token/desec-token.sh)"
```

To pass options, put the word `desec-token` after the script; it fills `$0`. For example, to see all tokens:

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/abafdez/homelab-scripts/refs/tags/desec-token/v2.0.0/tools/desec-token/desec-token.sh)" desec-token --show
```

Or download it once and run it like any script:

```bash
curl -fsSL https://raw.githubusercontent.com/abafdez/homelab-scripts/refs/tags/desec-token/v2.0.0/tools/desec-token/desec-token.sh -o desec-token.sh && chmod +x desec-token.sh
```

Examples. Replace the domains, names, addresses and token names with your own:

```bash
# Look before you change anything
./desec-token.sh --show                    # every token, one line each
./desec-token.sh --show certbot            # one token: settings, flags, policies

# Certificates: an ACME client that renews host.example.com and *.example.com
./desec-token.sh --acme host.example.com --acme '*.example.com' certbot

# A new dynDNS token for a router, usable only from its address
./desec-token.sh --create --subnet 192.0.2.10/32 --dyndns home.example.dedyn.io router

# CI that manages one whole domain, except its delegation records
./desec-token.sh --allow example.com --deny example.com/@/NS --deny example.com/@/DS ci

# Only TXT records anywhere in one domain, expiring after 90 days unused
./desec-token.sh --allow 'example.com/*/TXT' --max-unused '90 00:00:00' txt-bot

# Change only the settings of an existing token: no rules, IP restriction
./desec-token.sh --read-only --no-test --subnet 198.51.100.0/24 reader

# What would change, without changing it
./desec-token.sh --dry-run --acme host.example.com certbot
```

### Token settings options

| Option | Meaning |
|---|---|
| `--create` | create the token if it doesn't exist (with a terminal it asks instead) |
| `--secret-file FILE` | new token: write its secret to FILE (0600, must not exist) instead of the terminal. **Required without a terminal**, otherwise the run stops before creating anything |
| `--subnet CIDR` | only usable from this IP/subnet (repeatable). `any` lifts the restriction |
| `--max-age D` / `--max-unused D` | expiry, in deSEC's format `DD HH:MM:SS` (e.g. `'90 00:00:00'`), or `none` |
| `--perm-create-domain` / `--perm-delete-domain` | allow creating/deleting domains. Without them, the tool offers to turn these flags off |
| `--auto-policy` | domains the token creates get a write policy (needs `--default deny`) |

These apply to a new token, and also change an existing one.

### Other options

| Option | Meaning |
|---|---|
| `--show` | print a token's settings and policies (no name: list all tokens), change nothing |
| `--no-test` | skip the live test |
| `-n, --dry-run` | show what would change, change nothing |
| `-y, --yes` | answer yes to confirmations: turning flags off, changing the default policy. Never creates a token by itself |
| `--revoke-admin` | delete the admin token at the end |
| `--plain` | line prompts instead of whiptail dialogs |

Exit status: 0 = PASS, 1 = failed, or a test failed (don't use the token yet), 2 = wrong arguments.

Without a terminal (scripts, CI), everything must be given up front:
- the token name;
- the rules, or `--read-only`;
- the secrets in the environment;
- `--secret-file` with `--create`.

Confirmations count as "no" unless you pass `--yes`, so the run stops rather than guess.

## Rate limits

deSEC [limits API requests](https://desec.readthedocs.io/en/latest/rate-limits.html) per account, in a sliding window. The ones that matter here:

| What | Limit | Used for |
|---|---|---|
| token management | 50/min, 600/h | reading and changing the token and its policies |
| DNS reads | 10/s, 50/min | checking that test records don't exist yet; in the menu, listing existing host names (one read per domain, at most 10) |
| RRset writes, **per domain** | 2/s, 15/min, 100/h, 300/day | the test |
| everything | 2000/day | |

How the tool stays inside them:
- **Bulk writes.** The test creates all should-allow records of a domain in one request and deletes them in one, as deSEC recommends. Should-deny attempts go one by one, but there are few of them: one per deny rule, plus one probe per domain.
- **Pacing.** Every test write waits 0.6 s, below the 2/s limit.
- **429 answers.** It waits exactly as long as deSEC's `Retry-After` header says, then retries, up to 5 times. If deSEC asks for more than 5 minutes (an hourly or daily limit), it stops and tells you how long. Nothing is lost: the same command run later continues where it stopped.

A typical run makes about 10–20 requests. Hundreds of rules, or many runs in a row, can reach the hourly limits.

## Security notes

- The admin token is the powerful one: use a temporary token and `--revoke-admin`.
- Secrets never go on a command line, so `ps` can't show them: curl reads the `Authorization` header through a pipe. On disk there are only the API answers in a private temp folder (0700, deleted on exit), plus `--secret-file` if you asked for it.
- A new token's secret is written to the terminal device, not stdout, so a `| tee` log doesn't capture it. Clear the screen afterwards.
- If the run stops after creating a token but before its policies exist (an error or Ctrl+C), the token is deleted again. It would otherwise be all-powerful, and its secret was never shown anyway.
- If it stops later, during the test, the token stays (its policies are in place), so its secret is handed over right then, to the terminal or `--secret-file`. It's never lost.
- `--show` leaves out the account email address, so the output is safe to paste.
- `--subnet` is the second lock: a stolen secret is useless from anywhere else.
- `--default allow` is for tokens meant to manage almost everything. The tool warns whenever a default allows writes.

## Testing (development)

Only for working on the script. [`tools/desec-token/test/run.sh`](../tools/desec-token/test/run.sh) runs it offline against `test/mock_desec.py`, a small fake of the deSEC API. Nothing touches the real deSEC. It runs unattended scenarios, and also the menus in plain mode, driven in a pseudo-terminal by `test/menu_drive.py`. It needs `python3` and `setsid`.

```bash
tools/desec-token/test/run.sh
```

To try the menus by hand against the mock (the fake admin secret is in `mock_desec.py`):

```bash
python3 tools/desec-token/test/mock_desec.py 8099 &
DESEC_API=http://127.0.0.1:8099/api/v1 tools/desec-token/desec-token.sh
```

API reference: [tokens and policies](https://desec.readthedocs.io/en/latest/auth/tokens.html), [endpoints](https://desec.readthedocs.io/en/latest/endpoint-reference.html), [rate limits](https://desec.readthedocs.io/en/latest/rate-limits.html).
