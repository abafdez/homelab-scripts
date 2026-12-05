# homelab-scripts

Proxmox VE scripts in the [community-scripts](https://community-scripts.org) layout. Container scripts use their engine (`build.func` from `community-scripts/core`); host tools are standalone.

## Scripts

| Script | Kind | What it does | Docs |
|---|---|---|---|
| `certs` | container | Per-host Let's Encrypt certificates: lego v5 + deSEC in a small CT, installed into the host GUI and other CTs by `certctl` | [docs/certs.md](docs/certs.md) |
| `pve-shell` | host tool | Coloured "where am I" prompt (red `HOST`, green `CT`, ...) on the host and in its containers | [docs/pve-shell.md](docs/pve-shell.md) |

Read a script's doc before running it: it lists the prerequisites, the values to supply and the firewall needs. All commands below run in the Proxmox host shell as root and install from `main`; to pin a release, see [Security](#security).

## certs

Needs your base domain. The first command installs certctl on the host, the second builds the container. Full steps: [docs/certs.md](docs/certs.md).

```bash
curl -fsSL https://raw.githubusercontent.com/abafdez/homelab-scripts/main/tools/certs/certctl -o /usr/local/sbin/certctl && chmod 0755 /usr/local/sbin/certctl
var_certs_domain=example.com bash -c "$(curl -fsSL https://raw.githubusercontent.com/abafdez/homelab-scripts/main/ct/certs.sh)"
```

Replace `example.com` with your base domain.

You paste the deSEC token when the container's install asks. Afterwards: `certctl status`, `certctl add`, `certctl help`.

## pve-shell

No values needed. Full details: [docs/pve-shell.md](docs/pve-shell.md).

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/abafdez/homelab-scripts/main/tools/pve-shell/pve-shell.sh)"
```

A checklist asks which running containers get it too. Non-interactive: append `pve-shell install --cts all` (or `--cts 101,105`, `--cts none`). Remove with `pve-shell uninstall`.

## Pinning a container script to a release tag

The commands above follow `main`. To install a container script from a tag instead:

```bash
export COMMUNITY_SCRIPTS_URL=https://raw.githubusercontent.com/abafdez/homelab-scripts/<tag>
bash -c "$(curl -fsSL "$COMMUNITY_SCRIPTS_URL/ct/<app>.sh")"
```

Both lines are needed: without `COMMUNITY_SCRIPTS_URL` the container's install script comes from `main`. The container's `update` stays on the same tag.

## Security

These scripts run as root, on the host and inside the containers, fetched from this repository. Whoever can change what that URL serves can run code as root on every host that uses it.

- Once a release exists, install from its tag (or, stronger, a commit SHA) rather than `main`: replace `main` with the tag in the URLs, and for container scripts also set `COMMUNITY_SCRIPTS_URL` (below). Check the tag contains the script: a tag only has what existed when it was made (e.g. `v0.2.0` has no pve-shell).
- If you fork it: 2FA on your GitHub account, and a ruleset on `main` and `v*` tags that blocks force-pushes and deletions.
- Releases (lego, etc.) come from their upstream GitHub releases, and the engine from `community-scripts/core`: the same trust as any community-scripts install.
- No secrets live in this repo. Scripts ask for them inside the container and store them 0600.
