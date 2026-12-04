#!/usr/bin/env bash

# Copyright (c) 2026
# Author: abafdez
# License: MIT
# Source: https://go-acme.github.io/lego/ | Github: https://github.com/go-acme/lego

source /dev/stdin <<<"$FUNCTIONS_FILE_PATH"
color
verb_ip6
catch_errors
setting_up_container
network_check
update_os

if [[ -z "${COMMUNITY_SCRIPTS_URL:-}" ]]; then
  msg_error "COMMUNITY_SCRIPTS_URL is not set; can't fetch the certctl helper scripts."
  exit 1
fi

msg_info "Installing Dependencies"
$STD apt install -y jq openssl bind9-dnsutils unattended-upgrades
msg_ok "Installed Dependencies"

# lego v5 only: the .lego.yml that certctl writes uses the v5 format.
fetch_and_deploy_gh_release "lego" "go-acme/lego" "prebuild" "latest" "/opt/lego" "lego_*_linux_$(arch_resolve).tar.gz" "v5."
ln -sf /opt/lego/lego /usr/local/bin/lego

msg_info "Installing certctl helper scripts"
install -d -m 0700 /etc/lego /var/lib/lego /var/lib/certctl-hook
install -d -m 0755 /usr/local/lib/certctl /srv/outbox
for f in renew deploy-hook preflight; do
  curl -fsSL "${COMMUNITY_SCRIPTS_URL}/tools/certs/ct/${f}" -o "/usr/local/lib/certctl/${f}"
  bash -n "/usr/local/lib/certctl/${f}"
  chmod 0755 "/usr/local/lib/certctl/${f}"
done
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
msg_ok "Installed certctl helper scripts"

# The token is typed here, inside the container, so it never touches the host.
# Deliberately no var_* override: those values can end up in saved defaults on the host.
echo -e "${TAB3}Paste the deSEC token made for THIS host (its policies must already be added and tested)."
token=""
while [[ -z "$token" ]]; do
  read -r -s -p "${TAB3}deSEC token (input hidden): " token
  echo
done
(
  umask 077
  printf 'DESEC_TOKEN=%s\nDESEC_PROPAGATION_TIMEOUT=300\nDESEC_POLLING_INTERVAL=5\n' "$token" >/etc/lego/desec.env
)
unset token
msg_ok "Stored the deSEC token in /etc/lego/desec.env"

motd_ssh
customize
cleanup_lxc
