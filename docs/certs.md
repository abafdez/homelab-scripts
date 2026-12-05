# Certs: per-host Let's Encrypt certificates (lego v5 + deSEC)

One small unprivileged container per Proxmox host runs [lego](https://go-acme.github.io/lego/) with that host's deSEC token. It drops new certificates into an outbox folder that is bind-mounted from the host. The host checks each one and installs it into itself (`pvenode cert set`) or into a container (`pct push`).

```
cert CT (lego + deSEC token) --writes--> outbox (bind mount) --read by--> PVE host --installs--> host GUI / Caddy / PBS / Cockpit
```

The container part is a normal community-scripts container. The host part is `certctl` (`tools/certs/certctl`), which you install on the host first. The engine then runs it as its post-install hook (`var_post_install=/usr/local/sbin/certctl`, set by `ct/certs.sh`).

## Prerequisites

1. **deSEC token for this host**, with its policies added and tested (policies: a default policy with write off, plus one `TXT` write policy per `_acme-challenge.<label>` in the challenge zone; without policies a deSEC token can write every record in the account).
2. **Cloudflare CNAME** for each name: `_acme-challenge.<label>.example.com` → `_acme-challenge.<label>.acme.example.com`. `certctl add` prints the exact records.
3. **Firewall rules for the cert CT's IP** (for block-by-default firewalls):

   | Destination | Port | Why |
   |---|---|---|
   | Debian mirrors (`deb.debian.org`, `security.debian.org`) | TCP 443/80 | OS install and updates |
   | GitHub (`github.com`, `api.github.com`, `objects.githubusercontent.com`, `raw.githubusercontent.com`) | TCP 443 | lego releases, helper scripts, engine |
   | `desec.io` | TCP 443 | deSEC API (writes the challenge TXT records) |
   | Let's Encrypt (`acme-v02.api.letsencrypt.org`, `acme-staging-v02.api.letsencrypt.org`) | TCP 443 | ACME |
   | deSEC nameservers (`ns1.desec.io`, `ns2.desec.org`) | UDP+TCP 53 | lego checks propagation there |
   | your resolver | UDP+TCP 53 | normal DNS, CNAME checks |

   `certctl preflight` tells you which one is missing.

## Values to supply

| Variable | Required | Default | Meaning |
|---|---|---|---|
| `var_certs_domain` | **yes** | – | base domain, e.g. `example.com` |
| `var_certs_zone` | no | `acme.<domain>` | deSEC challenge zone |
| `var_certs_email` | no | none | ACME account email |
| `var_certs_env` | no | `staging` | `staging` or `production` |
| `var_certs_notify` | no | none | ntfy topic URL for alerts (saved in the engine's app defaults on the host like every `var_*`; anyone who knows a public ntfy topic can read and post to it, so use a hard-to-guess topic or your own ntfy server with access control) |
| `var_certs_host_cert` | no | `yes` | issue a cert for this host's Proxmox GUI |
| `var_certs_host_name` | no | host's short name | name of that cert |
| `var_certs_host_domain` | no | `<hostname>.<domain>` | its domain |
| deSEC token | **yes** | – | typed by hand inside the container during the install (hidden, 5 min timeout) |

The host setup runs as a post-install hook with no terminal, so it can't ask: it takes these variables or the defaults. The base domain has no default; without it the hook stops with a clear message, and you finish with `certctl adopt <ctid>`, which asks interactively.

There is deliberately no variable for the deSEC token: the engine saves every `var_*` you set into its app defaults on the host. If you skip the token prompt, everything else is still set up; store it later with `certctl token`.

## Install (on the Proxmox host shell)

Two commands. In the second, replace `example.com` with your base domain (and add any other `var_certs_*=` values from the table above in front of it).

1. Install certctl on the host:

```bash
curl -fsSL https://raw.githubusercontent.com/abafdez/homelab-scripts/main/tools/certs/certctl -o /usr/local/sbin/certctl && chmod 0755 /usr/local/sbin/certctl
```

2. Build the cert container:

```bash
var_certs_domain=example.com bash -c "$(curl -fsSL https://raw.githubusercontent.com/abafdez/homelab-scripts/main/ct/certs.sh)"
```

The container's `update` and `certctl self-update` keep fetching from `main`.

To pin a release instead: replace `main` with the tag in both URLs, and put `COMMUNITY_SCRIPTS_URL=https://raw.githubusercontent.com/abafdez/homelab-scripts/<tag>` in front of the second command too (otherwise the container's install script still comes from `main`). Check the tag includes this flow: `v0.2.0` doesn't.

What happens:
1. The usual community-scripts menu (Default / Advanced) builds the container. Choose Advanced if you want to set the CT ID and a static IP yourself.
2. Inside the container: Debian updates, lego v5, the helper scripts and the renewal timer are installed. **You paste the deSEC token there**, so it never touches the host.
3. Back on the host, the engine runs `certctl` as the post-install hook (`certctl adopt <ctid>`, unattended). It saves the settings, bind-mounts the outbox, restarts the CT, sets up the deploy watcher, and requests and installs the host's GUI certificate. Its log: `/var/log/community-scripts/post-install-<ctid>.log`.

If the hook fails, the container is kept. Fix the cause and run `certctl adopt <ctid>`. Running it again is safe: earlier answers become the defaults, and configured certificates are kept.

## Daily use (on the host)

```bash
certctl status                                     # expiry, what is installed where, timers
certctl add app '*.app.example.com' caddy:100     # wildcard for Caddy
certctl add pbs pbs.example.com pbs:120
certctl add cockpit cockpit.example.com cockpit:110
certctl set-env production                         # once staging certs look right
certctl renew | deploy | preflight | token | remove <name> | help
```

Targets: `host`, `caddy:<ctid>`, `pbs:<ctid>`, `cockpit:<ctid>`, or `custom:<ctid>:<cert path>:<key path>:<group>[,<group>]:<reload command>`.

## Updates

- **Container** (lego, helper scripts): run `update` inside the CT, or `certctl update` from the host. lego stays on v5.x, because certctl writes the v5 config format. Helper scripts are replaced only when they changed. Debian security updates are applied by `unattended-upgrades`, installed with the container.
- **certctl on the host**: `certctl self-update` (downloads from the URL you installed from).

## Security

These scripts run as root on your Proxmox host and in the container, and they are fetched from this repository at install and update time. Whoever can change what that URL serves can run code as root on every host that uses it. So:

- **Install from a tag** rather than `main` once releases exist (see the pinning note under Install). A host then only runs code you deliberately released. To upgrade, set `REPO_URL` in `/etc/certctl/certctl.conf` to the new tag and run `certctl self-update`. For the strongest pin, use a commit SHA instead of a tag: tags can be moved, commits can't.
- **Protect the account and the repo**: 2FA on GitHub, and a ruleset on `main` and on tags `v*` that blocks force-pushes and deletions.
- **Read a release before you tag it.** lego itself comes from go-acme's GitHub releases, and the engine from `community-scripts/core`, both outside this repo. That's the same trust as any community-scripts install.

Secrets never live here. The deSEC token is typed into the container and stays in `/etc/lego/desec.env` (0600). Nothing in this repo, and nothing on the host, contains it. (`certctl token` reads a replacement on the host and passes it through a 0600 file in `/run`, which is RAM, deleted right after.)

The host never trusts the outbox's paths: the cert CT owns that folder, so `certctl deploy` reads each certificate and key through the container (`pct exec ... cat`, 64 KiB cap) into a private folder in `/run`, and validates and installs only those copies. Symlinks a compromised CT might plant resolve inside the CT, never to host files. Validation: the key matches, every configured domain is in the certificate exactly, and in production the chain must verify against the host's trust store. So a self-signed or leftover staging cert is refused.

Homelab shortcuts to be aware of: the outbox is a host bind mount into the cert CT, and the host has root over the target containers (`pct push`/`pct exec`). That's inherent to installing certs from the host.

## Files

| Where | What |
|---|---|
| host `/usr/local/sbin/certctl` | the host tool, also the post-install hook |
| host `/etc/certctl/certctl.conf`, `certs.conf` | settings, and which cert goes where |
| host `/var/lib/certctl/outbox/` | bind mount, written by the CT (owned by UID 100000) |
| host `/var/log/certctl.log` | install and deploy log |
| host `/var/log/community-scripts/post-install-<ctid>.log` | output of the post-install hook |
| CT `/etc/lego/.lego.yml` | generated by certctl; don't edit in the CT |
| CT `/etc/lego/desec.env` | the deSEC token (0600) |
| CT `/var/lib/lego/<env>/` | lego accounts and certificates |

Note: if this script is ever submitted upstream, the host-side part (certctl, the outbox, the deploy watcher) won't fit their rules. Community scripts only build and update containers.
