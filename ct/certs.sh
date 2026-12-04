#!/usr/bin/env bash
# Where this script, install/certs-install.sh and tools/certs/* are fetched from.
# The one value to change if you fork or rename the repo. (Remove this line if
# you ever submit the script upstream: there COMMUNITY_SCRIPTS_URL is set by the engine.)
export COMMUNITY_SCRIPTS_URL="${COMMUNITY_SCRIPTS_URL:-https://raw.githubusercontent.com/abafdez/homelab-scripts/main}"
_cs_boot="${COMMUNITY_SCRIPTS_CORE_DIR:-$(dirname "${BASH_SOURCE[0]}")/../../core}/core/build.func"
source "$_cs_boot" 2>/dev/null || source <(curl -fsSL "${COMMUNITY_SCRIPTS_CORE_URL:-https://raw.githubusercontent.com/community-scripts/core/main}/core/build.func")
# Copyright (c) 2026
# Author: abafdez
# License: MIT
# Source: https://go-acme.github.io/lego/ | Github: https://github.com/go-acme/lego

APP="Certs"
var_tags="${var_tags:-certs;lego}"
var_cpu="${var_cpu:-1}"
var_ram="${var_ram:-256}"
var_disk="${var_disk:-2}"
var_os="${var_os:-debian}"
var_version="${var_version:-13}"
var_unprivileged="${var_unprivileged:-1}"
var_arm64="${var_arm64:-yes}"

header_info "$APP"
variables
color
catch_errors

update_deb_based() {
  if [[ ! -x /usr/local/lib/certctl/renew ]]; then
    msg_error "No ${APP} Installation Found!"
    exit
  fi
  msg_info "Updating ${APP} LXC"
  apt_update_safe
  $STD apt upgrade -y
  msg_ok "Updated ${APP} LXC"

  # Stay on lego v5: the .lego.yml format certctl writes is the v5 one.
  if check_for_gh_release "lego" "go-acme/lego" "" "" "v5."; then
    fetch_and_deploy_gh_release "lego" "go-acme/lego" "prebuild" "latest" "/opt/lego" "lego_*_linux_$(arch_resolve).tar.gz" "v5."
    ln -sf /opt/lego/lego /usr/local/bin/lego
  fi

  msg_info "Updating certctl helper scripts"
  local f tmp
  for f in renew deploy-hook preflight; do
    tmp=$(mktemp)
    curl -fsSL "${COMMUNITY_SCRIPTS_URL}/tools/certs/ct/${f}" -o "$tmp"
    bash -n "$tmp"
    install -m 0755 "$tmp" "/usr/local/lib/certctl/${f}"
    rm -f "$tmp"
  done
  msg_ok "Updated certctl helper scripts"
  msg_ok "Updated successfully!"
}

function update_script() {
  header_info
  check_container_storage
  check_container_resources
  run_os_update
}

start
build_container
description

# Host side (runs on the Proxmox host, after the container is built):
# install certctl and let it set up the outbox, the deploy watcher and the first cert.
msg_info "Installing certctl on the Proxmox host"
_certctl_tmp=$(mktemp)
curl -fsSL "${COMMUNITY_SCRIPTS_URL}/tools/certs/certctl" -o "$_certctl_tmp"
bash -n "$_certctl_tmp"
install -m 0755 "$_certctl_tmp" /usr/local/sbin/certctl
rm -f "$_certctl_tmp"
msg_ok "Installed certctl on the Proxmox host"

/usr/local/sbin/certctl adopt "$CTID" ||
  msg_warn "certctl host setup did not finish. Fix the cause shown above, then run: certctl adopt ${CTID}"

msg_ok "Completed successfully!\n"
echo -e "${CREATING}${GN}${APP} setup has been successfully initialized!${CL}"
echo -e "${INFO}${YW}Manage certificates from this Proxmox host with:${CL}"
echo -e "${TAB}${BGN}certctl status${CL}  ${BGN}certctl add${CL}  ${BGN}certctl help${CL}"
