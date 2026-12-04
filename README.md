# homelab-scripts

Proxmox VE scripts in the [community-scripts](https://community-scripts.org) layout, using their engine (`build.func` from `community-scripts/core`).

## Certs: per-host Let's Encrypt certificates (lego v5 + deSEC)

One small unprivileged container per Proxmox host runs [lego](https://go-acme.github.io/lego/) with that host's deSEC token. It drops new certificates into an outbox folder that is bind-mounted from the host. The host checks each one and installs it into itself (`pvenode cert set`) or into a container (`pct push`).

```
cert CT (lego + deSEC token) --writes--> outbox (bind mount) --read by--> PVE host --installs--> host GUI / Caddy / PBS / Cockpit
```

### Before you run it

1. **deSEC token for this host**, with its policies added and tested (policies: a default policy with write off, plus one `TXT` write policy per `_acme-challenge.<label>` in the challenge zone; without policies a deSEC token can write every record in the account).
2. **Cloudflare CNAME** for each name: `_acme-challenge.<label>.example.com` → `_acme-challenge.<label>.acme.example.com`. `certctl add` prints the exact records.
3. **Firewall rules for the cert CT's IP**:
   - TCP 443 out: Debian mirrors, GitHub, `desec.io`, Let's Encrypt
   - UDP and TCP 53 out to deSEC's nameservers (lego checks propagation there)

   `certctl preflight` tells you which one is missing.

### Install (on the Proxmox host shell)

Install from a release tag (recommended, see [Security](#security)):

```bash
REF=v0.2.0
U="https://raw.githubusercontent.com/abafdez/homelab-scripts/$REF"
COMMUNITY_SCRIPTS_URL="$U" bash -c "$(curl -fsSL "$U/ct/certs.sh")"
```

Or follow `main` (always the newest code):

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/abafdez/homelab-scripts/main/ct/certs.sh)"
```

Whichever URL you use is remembered: the container's `update` and `certctl self-update` fetch scripts from the same tag or branch.

What happens:
1. The usual community-scripts menu (Default / Advanced) builds the container. Choose Advanced if you want to set the CT ID and a static IP yourself.
2. Inside the container: Debian updates, lego v5, the helper scripts and the renewal timer are installed. **You paste the deSEC token there**, so it never touches the host.
3. Back on the host: `certctl` is installed to `/usr/local/sbin/certctl` and runs `certctl adopt <ctid>`. That asks for the base domain, challenge zone and Let's Encrypt environment (staging by default), bind-mounts the outbox, restarts the CT, sets up the deploy watcher, and requests and installs the host's GUI certificate.

### Daily use (on the host)

```bash
certctl status                                     # expiry, what is installed where, timers
certctl add app '*.app.example.com' caddy:100     # wildcard for Caddy
certctl add pbs pbs.example.com pbs:120
certctl add cockpit cockpit.example.com cockpit:110
certctl set-env production                         # once staging certs look right
certctl renew | deploy | preflight | token | remove <name> | help
```

Targets: `host`, `caddy:<ctid>`, `pbs:<ctid>`, `cockpit:<ctid>`, or `custom:<ctid>:<cert path>:<key path>:<group>[,<group>]:<reload command>`.

### Updates

- **Container** (Debian, lego, helper scripts): run `update` inside the CT, or `certctl update` from the host. lego stays on v5.x, because certctl writes the v5 config format.
- **certctl on the host**: `certctl self-update` (downloads from this repo).

### Security

These scripts run as root on your Proxmox host and in the container, and they are fetched from this repository at install and update time. Whoever can change what that URL serves can run code as root on every host that uses it. So:

- **Install from a tag**, not `main`. A host then only runs code you deliberately released. To upgrade, set `REPO_URL` in `/etc/certctl/certctl.conf` to the new tag and run `certctl self-update`. For the strongest pin, use a commit SHA instead of a tag: tags can be moved, commits can't.
- **Protect the account and the repo**: 2FA on GitHub, and a ruleset on `main` and on tags `v*` that blocks force-pushes and deletions.
- **Read a release before you tag it.** lego itself comes from go-acme's GitHub releases, and the engine from `community-scripts/core`, both outside this repo. That's the same trust as any community-scripts install.

Secrets never live here. The deSEC token is typed into the container and stays in `/etc/lego/desec.env` (0600). Nothing in this repo, and nothing on the host, contains it.

### Unattended host setup

`certctl adopt` skips any question whose variable is set (an empty value counts as an answer):
`var_certs_domain`, `var_certs_zone`, `var_certs_email`, `var_certs_env` (staging|production), `var_certs_notify`, `var_certs_host_cert` (yes|no), `var_certs_host_name`, `var_certs_host_domain`.
The deSEC token is always typed by hand. There is deliberately no variable for it, because var values can be saved in the engine's defaults on the host.

### Files

| Where | What |
|---|---|
| host `/etc/certctl/certctl.conf`, `certs.conf` | settings, and which cert goes where |
| host `/var/lib/certctl/outbox/` | bind mount, written by the CT (owned by UID 100000) |
| host `/var/log/certctl.log` | install and deploy log |
| CT `/etc/lego/.lego.yml` | generated by certctl; don't edit in the CT |
| CT `/etc/lego/desec.env` | the deSEC token (0600) |
| CT `/var/lib/lego/<env>/` | lego accounts and certificates |

Note: if this script is ever submitted upstream, the host-side part (certctl, the outbox, the deploy watcher) won't fit their rules. Community scripts only build and update containers.
