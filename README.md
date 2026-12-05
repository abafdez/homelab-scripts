# homelab-scripts

Proxmox VE scripts in the [community-scripts](https://community-scripts.org) layout, using their engine (`build.func` from `community-scripts/core`).

## Scripts

| Script | What it does | Docs |
|---|---|---|
| `certs` | Per-host Let's Encrypt certificates: lego v5 + deSEC in a small CT, installed into the host GUI and other CTs by `certctl` | [docs/certs.md](docs/certs.md) |

## How to install

Read the script's doc first: it lists the prerequisites and the values to supply. Then, on the Proxmox host shell, install from a release tag:

```bash
export COMMUNITY_SCRIPTS_URL=https://raw.githubusercontent.com/abafdez/homelab-scripts/<tag>
bash -c "$(curl -fsSL "$COMMUNITY_SCRIPTS_URL/ct/<app>.sh")"
```

Both lines are needed: without `COMMUNITY_SCRIPTS_URL` the container's install script comes from `main`. The container's `update` stays on the same tag.

## Security

These scripts run as root, on the host at install time and inside the containers on every update, fetched from this repository. Whoever can change what that URL serves can run code as root on every host that uses it.

- Install from a tag (or, stronger, a commit SHA), not `main`.
- If you fork it: 2FA on your GitHub account, and a ruleset on `main` and `v*` tags that blocks force-pushes and deletions.
- Releases (lego, etc.) come from their upstream GitHub releases, and the engine from `community-scripts/core`: the same trust as any community-scripts install.
- No secrets live in this repo. Scripts ask for them inside the container and store them 0600.
