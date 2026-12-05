#!/usr/bin/env bash

# Copyright (c) 2026 abafdez
# Author: abafdez
# License: MIT | https://github.com/abafdez/homelab-scripts/raw/main/LICENSE
# Source: https://go-acme.github.io/lego/ | Github: https://github.com/go-acme/lego

# =============================================================================
# install/certs-install.sh: runs INSIDE the new cert container, once, as root.
#
# Where it fits (the whole certs flow, see docs/certs.md):
#   1. On the host you run ct/certs.sh. The community-scripts engine shows its
#      menu, creates the container, then pipes THIS file into it and runs it.
#   2. This file: installs lego, the three helper scripts, a daily renewal
#      timer, and asks for the deSEC token (typed here, so it never touches
#      the host).
#   3. Back on the host, the engine runs certctl as its post-install hook
#      (certctl adopt <ctid>): bind-mounts the outbox into this container,
#      writes /etc/lego/.lego.yml and gets the first certificate.
#
# What ends up in the container:
#   /opt/lego/lego (+ /usr/local/bin/lego symlink)  lego v5 binary
#   /usr/local/lib/certctl/{renew,deploy-hook,preflight}  helpers from tools/certs/ct/
#   /etc/lego/desec.env           the deSEC token (0600)
#   /etc/lego/.lego.yml           written later by certctl on the host, not here
#   /var/lib/lego/                lego's accounts and certificates
#   /var/lib/certctl-hook/        deploy-hook's memory of which cert files exist
#   /srv/outbox/                  empty mount point; certctl bind-mounts the host's outbox here
#   certctl-renew.timer/.service  daily "lego renew"
#
# Variables the engine gives us: COMMUNITY_SCRIPTS_URL (the repo URL/tag this
# install was started from), FUNCTIONS_FILE_PATH (the engine's helper library),
# STD (empty, or "silent" to hide command output unless verbose mode is on).
# =============================================================================

# --- Engine bootstrap: these seven lines are fixed, in this order -------------
# Loads the engine's helper functions (msg_info, fetch_and_deploy_gh_release...).
source /dev/stdin <<<"$FUNCTIONS_FILE_PATH"
color                 # colour variables (YW, GN, CL, TAB3...) for messages
verb_ip6              # verbose mode / IPv6 handling as chosen in the menu
catch_errors          # error trap: any failing command aborts the install with a message
setting_up_container  # basic OS fixes (timezone file, /etc permissions), waits for the network
network_check         # checks internet + DNS from inside the container
update_os             # apt update/upgrade; also loads the extra helpers used below

# --- Debian packages ----------------------------------------------------------
# openssl         certctl and preflight inspect certificates with it
# bind9-dnsutils  provides `dig`, used by preflight to check CNAMEs and deSEC's nameservers
# unattended-upgrades  Debian security updates without anyone logging in
# (curl, jq, sudo etc. are already installed by the engine: don't add them.)
msg_info "Installing Dependencies"
$STD apt install -y \
  openssl \
  bind9-dnsutils \
  unattended-upgrades
msg_ok "Installed Dependencies"

# --- lego ----------------------------------------------------------------------
# Engine helper: downloads the latest go-acme/lego GitHub release matching the
# pattern for this CPU (arch_resolve -> amd64/arm64), unpacks it into /opt/lego
# and records the version in ~/.lego. ct/certs.sh's update uses the same name
# ("lego") and the same "v5." prefix to know whether a newer v5.x exists.
# Pinned to v5 because the .lego.yml certctl writes is the v5 config format;
# a v6 might change it.
fetch_and_deploy_gh_release "lego" "go-acme/lego" "prebuild" "latest" "/opt/lego" "lego_*_linux_$(arch_resolve).tar.gz" "v5."
ln -sf /opt/lego/lego /usr/local/bin/lego

# --- Folders and helper scripts ----------------------------------------------
# The helpers are this repo's own files (tools/certs/ct/), not a release, so
# they're fetched with curl from COMMUNITY_SCRIPTS_URL: the same tag/branch this
# install came from. Each one is syntax-checked (bash -n) before being installed.
#   renew        runs `lego` with /etc/lego/.lego.yml (called by the timer and by certctl renew)
#   deploy-hook  lego calls it after each new cert; copies it into /srv/outbox for the host
#   preflight    certctl preflight runs it: checks network, token and CNAMEs
# Folder modes: 0700 where secrets/keys live, 0755 for scripts and the mount point.
msg_info "Installing certctl helper scripts"
install -d -m 0700 /etc/lego /var/lib/lego /var/lib/certctl-hook
install -d -m 0755 /usr/local/lib/certctl /srv/outbox
for f in renew deploy-hook preflight; do
  tmp=$(mktemp)
  curl -fsSL "${COMMUNITY_SCRIPTS_URL}/tools/certs/ct/${f}" -o "$tmp"
  bash -n "$tmp"
  install -m 0755 "$tmp" "/usr/local/lib/certctl/${f}"
  rm -f "$tmp"
done
msg_ok "Installed certctl helper scripts"

# --- Daily renewal timer --------------------------------------------------------
# A oneshot service that runs the renew helper, triggered by a daily timer.
# lego itself decides whether each cert is due for renewal (well before expiry),
# so running it daily is cheap. The start time is randomised per container
# (01:00-05:59, plus up to 1h more) so many hosts don't hit Let's Encrypt at
# once. Persistent=true: if the CT was off at that time, it runs at next boot.
# The timer is enabled here but only started by certctl adopt, once
# /etc/lego/.lego.yml exists (before that, lego would have nothing to do).
msg_info "Creating Renewal Timer"
cat <<EOF >/etc/systemd/system/certctl-renew.service
[Unit]
Description=certctl: obtain and renew certificates with lego
Wants=network-online.target
After=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/local/lib/certctl/renew
NoNewPrivileges=yes
EOF
cat <<EOF >/etc/systemd/system/certctl-renew.timer
[Unit]
Description=certctl: daily certificate renewal check

[Timer]
OnCalendar=*-*-* $(printf '%02d:%02d' $((1 + RANDOM % 5)) $((RANDOM % 60)))
RandomizedDelaySec=1h
Persistent=true

[Install]
WantedBy=timers.target
EOF
systemctl daemon-reload
systemctl enable -q certctl-renew.timer
msg_ok "Created Renewal Timer"

# --- deSEC token ----------------------------------------------------------------
# The token lets lego write the _acme-challenge TXT records in the deSEC zone.
# It's typed here, inside the container, so it never touches the host.
#
# Why not the usual community-scripts ways of asking:
#   - No var_* (e.g. var_certs_token): the engine saves every exported var_*
#     into the app defaults file on the host, so the token would end up there.
#   - No prompt_password: inside the container the engine treats every menu
#     mode as unattended, so prompt_* return their default at once and never
#     ask. Fine for optional values, useless for a required secret.
#     (Upstream's newt-install.sh uses read -s for the same reason.)
#
# How it works:
#   - `: </dev/tty` tests whether there is a terminal at all. No terminal
#     (unattended run) -> skip the prompt entirely.
#   - read -s hides the input, -t 300 gives up after 5 minutes so the install
#     never hangs. Empty Enter asks again; a timeout leaves the loop.
#   - The token is written with umask 077 inside ( ... ), so the file is
#     created 0600 and the umask change doesn't leak into the rest of the script.
#   - No token? The install still succeeds. certctl adopt notices the missing
#     /etc/lego/desec.env, sets up everything else, and tells you to run
#     `certctl token` on the host.
token=""
if : 2>/dev/null </dev/tty; then
  echo -e "${TAB3}Paste the deSEC token made for THIS host (its policies must already be added and tested)."
  while [[ -z "$token" ]]; do
    if ! read -r -s -t 300 -p "${TAB3}deSEC token (input hidden, 5 min): " token </dev/tty; then
      echo
      break
    fi
    echo
  done
fi
if [[ -n "$token" ]]; then
  msg_info "Storing deSEC Token"
  (
    umask 077
    # DESEC_* are read by lego's deSEC provider (via envFile in .lego.yml):
    # wait up to 300s for the TXT record to appear on deSEC's nameservers, checking every 5s.
    printf 'DESEC_TOKEN=%s\nDESEC_PROPAGATION_TIMEOUT=300\nDESEC_POLLING_INTERVAL=5\n' "$token" >/etc/lego/desec.env
  )
  msg_ok "Stored deSEC Token in /etc/lego/desec.env"
else
  msg_warn "No deSEC token entered. Store it later from the host with: certctl token"
fi
unset token

# --- Engine closing: these three lines are fixed ---------------------------------
motd_ssh     # login banner (and SSH only if you enabled it in the menu)
customize    # root autologin on the console if chosen, and the `update` command
cleanup_lxc  # cleans apt caches and temp files to keep the container small
