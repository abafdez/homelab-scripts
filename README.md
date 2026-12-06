# homelab-scripts

Homelab tools: Proxmox VE scripts in the [community-scripts](https://community-scripts.org) layout, and tools that run anywhere.

## Scripts

| Script | Kind | What it does | Docs |
|---|---|---|---|
| `desec-token-web` | web page (any browser) | deSEC Token Manager: shows, sets and live-tests what a deSEC API token may write: records, domains, types, IP restriction, expiry | [docs/desec-token-web.md](docs/desec-token-web.md) |
| `desec-token` | script (any machine) | The same from a terminal, for scripts and CI | [docs/desec-token.md](docs/desec-token.md) |
| `pve-shell` | host tool | Coloured "where am I" prompt (red `HOST`, green `CT`, ...) on the host and in its containers | [docs/pve-shell.md](docs/pve-shell.md) |

Read a tool's doc before using it: it lists the prerequisites, the values to supply and the firewall needs. pve-shell runs in the Proxmox host shell as root; the desec-token tools run anywhere, without root.

## desec-token-web

One self-contained HTML page: it talks to deSEC's API straight from your browser, and secrets stay in the page's memory. Needs an admin token (*Can manage tokens*). Full details: [docs/desec-token-web.md](docs/desec-token-web.md).

How it will be published isn't decided yet. For now, download it and open it in your browser:

```bash
curl -fsSL https://raw.githubusercontent.com/abafdez/homelab-scripts/refs/tags/desec-token-web/v2.0.0/tools/desec-token-web/index.html -o desec-token.html
```

## desec-token

Runs on any machine with bash, curl and jq; no root. Needs an admin token (*Can manage tokens*). Asks for everything that's missing, in whiptail dialogs when installed (line prompts otherwise). Full details: [docs/desec-token.md](docs/desec-token.md).

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/abafdez/homelab-scripts/refs/tags/desec-token/v2.0.0/tools/desec-token/desec-token.sh)"
```

With options, append `desec-token` and then them, e.g. `desec-token --show` (list tokens) or `desec-token --acme host.example.com certbot`. Rules: `--allow`/`--deny DOMAIN/SUBNAME/TYPE`, `--acme NAME`, `--dyndns NAME`; `--dry-run` only shows.

## pve-shell

No values needed. Full details: [docs/pve-shell.md](docs/pve-shell.md).

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/abafdez/homelab-scripts/refs/tags/pve-shell/v0.1.0/tools/pve-shell/pve-shell.sh)"
```

A checklist asks which running containers get it too. Non-interactive: append `pve-shell install --cts all` (or `--cts 101,105`, `--cts none`). Remove with `pve-shell uninstall`.

## Versions

Each tool has its own version and is released with a tag `<tool>/vX.Y.Z` ([Semantic Versioning](https://semver.org)). The commands above use each tool's latest release. Changes per release: [CHANGELOG.md](CHANGELOG.md) and the [GitHub releases](https://github.com/abafdez/homelab-scripts/releases).

- To use another release, change the tag in the URL, e.g. `refs/tags/desec-token/v2.0.0`.
- A major version (`3.0.0`) can break options, defaults or output; minor and patch releases don't. Versions below `1.0.0` can change anything.
- `main` holds what's merged but not yet released. Don't run it on a real host.

## Security

The host tools run as root, fetched from this repository. Whoever can change what that URL serves can run code as root on every host that uses it. The same goes for the web page and the secrets typed into it.

- Use a release tag, as the commands above do, never `main`. A tag is protected from being moved or deleted. For the strongest pin, use the commit SHA the tag points to.
- If you fork it: 2FA on your GitHub account, and rulesets on `main` and on the tags that block force-pushes, updates and deletions (see [CONTRIBUTING.md](CONTRIBUTING.md#one-time-github-settings)).
- No secrets live in this repo. The tools ask for them and never store them in the repo or in logs.
