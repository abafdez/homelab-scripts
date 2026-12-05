#!/usr/bin/env bash
# --- Engine loader: keep these lines exactly as they are ------------------------
# _CS_DEFAULT_URL: where the engine fetches install/certs-install.sh from when
# you don't set COMMUNITY_SCRIPTS_URL yourself. To install from a tag, set
# COMMUNITY_SCRIPTS_URL=https://raw.githubusercontent.com/abafdez/homelab-scripts/<tag>
# before running this; don't edit this line.
_CS_DEFAULT_URL="https://raw.githubusercontent.com/abafdez/homelab-scripts/main"
# Load the community-scripts engine (build.func): a local checkout of
# community-scripts/core if there is one next to this repo, otherwise from GitHub.
_cs_boot="${COMMUNITY_SCRIPTS_CORE_DIR:-$(dirname "${BASH_SOURCE[0]}")/../../core}/core/build.func"
source "$_cs_boot" 2>/dev/null || source <(curl -fsSL "${COMMUNITY_SCRIPTS_CORE_URL:-https://raw.githubusercontent.com/community-scripts/core/main}/core/build.func")
# Copyright (c) 2026 abafdez
# Author: abafdez
# License: MIT | https://github.com/abafdez/homelab-scripts/raw/main/LICENSE
# Source: https://go-acme.github.io/lego/ | Github: https://github.com/go-acme/lego

# =============================================================================
# ct/certs.sh: runs ON THE PROXMOX HOST. Builds the cert container, and is
# also re-run INSIDE that container whenever you type `update` there.
#
# The whole certs flow (details in docs/certs.md):
#   0. Beforehand, you install certctl on the host (/usr/local/sbin/certctl).
#   1. This script: engine menu -> creates the container -> the engine runs
#      install/certs-install.sh inside it (lego, helpers, timer, deSEC token).
#   2. The engine then runs /usr/local/sbin/certctl on the host as its
#      post-install hook (no terminal, output to
#      /var/log/community-scripts/post-install-<ctid>.log). certctl sees it's
#      being run as a hook and does `certctl adopt <ctid>`: outbox bind mount,
#      lego config, deploy watcher, first certificate.
#   3. From then on you use `certctl ...` on the host.
#
# Rules this file follows (CLAUDE.md): no pct/host commands here, no functions
# other than update_script/update_deb_based; host work belongs in the hook.
# =============================================================================

# --- Container defaults ----------------------------------------------------------
# APP is shown in the menu; the engine derives NSAPP=certs from it, which is
# why the files are ct/certs.sh and install/certs-install.sh.
# Every var_* uses "${var_x:-default}" so you can override it when running,
# e.g.  var_ram=512 bash -c "$(curl ...)"
APP="Certs"
var_tags="${var_tags:-certs;lego}"      # Proxmox tags shown on the CT
var_cpu="${var_cpu:-1}"
var_ram="${var_ram:-256}"               # MB; lego needs very little
var_disk="${var_disk:-2}"               # GB
var_os="${var_os:-debian}"
var_version="${var_version:-13}"
var_arm64="${var_arm64:-yes}"           # lego publishes arm64 builds too
var_unprivileged="${var_unprivileged:-1}" # unprivileged CT: root inside = UID 100000 on the host

# --- Host-side hook --------------------------------------------------------------
# After the container is built, the engine runs this file on the host with
# APP, NSAPP, CTID, IP, HN, STORAGE, BRG set. It must already exist, so
# install certctl first (docs/certs.md). If it's missing, the engine says so
# and keeps the container; finish with `certctl adopt <ctid>` later.
var_post_install="${var_post_install:-/usr/local/sbin/certctl}"

# Settings for the hook (certctl adopt). It has no terminal, so it can't ask:
# it uses these or the defaults. Only var_certs_domain is required.
# Exported so they reach the hook's environment. Not the deSEC token: that is
# typed inside the container, because the engine saves every exported var_*
# into its app defaults on the host. Meanings and defaults: docs/certs.md.
export var_certs_domain="${var_certs_domain:-}"         # base domain, e.g. example.com (required)
export var_certs_zone="${var_certs_zone:-}"             # deSEC challenge zone (default acme.<domain>)
export var_certs_email="${var_certs_email:-}"           # ACME account email (optional)
export var_certs_env="${var_certs_env:-}"               # staging (default) | production
export var_certs_notify="${var_certs_notify:-}"         # ntfy URL for alerts (optional)
export var_certs_host_cert="${var_certs_host_cert:-}"   # yes (default) | no: cert for this host's GUI
export var_certs_host_name="${var_certs_host_name:-}"   # name of that cert (default: short hostname)
export var_certs_host_domain="${var_certs_host_domain:-}" # its domain (default: <hostname>.<domain>)

# --- Engine setup (fixed) -----------------------------------------------------------
header_info "$APP"  # ASCII banner
variables           # derives NSAPP, var_install, etc. from APP
color               # colour variables for messages
catch_errors        # error trap

# --- Update (runs inside the container when you type `update`) ------------------------
# `update` re-downloads this ct/certs.sh from the URL the container was built
# from and calls update_script(). run_os_update picks update_<family>() for
# the container's OS; we only support Debian, so only update_deb_based exists.
# Every path ends with `exit`, so the build code at the bottom never runs inside
# the container. Running update twice in a row must change nothing.
update_deb_based() {
  # Not a certs container (or broken): stop without touching anything.
  if [[ ! -x /usr/local/lib/certctl/renew ]]; then
    msg_error "No ${APP} Installation Found!"
    exit
  fi

  # lego: check_for_gh_release compares ~/.lego (written at install) with the
  # newest go-acme/lego release starting with "v5." and returns true only if
  # it's newer. Stay on v5: the .lego.yml format certctl writes is the v5 one.
  if check_for_gh_release "lego" "go-acme/lego" "" "" "v5."; then
    fetch_and_deploy_gh_release "lego" "go-acme/lego" "prebuild" "latest" "/opt/lego" "lego_*_linux_$(arch_resolve).tar.gz" "v5."
    ln -sf /opt/lego/lego /usr/local/bin/lego
    msg_ok "Updated lego"
  fi

  # Helper scripts (tools/certs/ct/ in this repo), from the same URL (tag or
  # branch) the container was built from: `update` exports COMMUNITY_SCRIPTS_URL.
  # Download each, syntax-check it, and replace the installed copy only if it
  # differs (cmp -s), so an up-to-date container is left alone.
  local f tmp changed=0
  for f in renew deploy-hook preflight; do
    tmp=$(mktemp)
    curl -fsSL "${COMMUNITY_SCRIPTS_URL}/tools/certs/ct/${f}" -o "$tmp"
    bash -n "$tmp"
    if ! cmp -s "$tmp" "/usr/local/lib/certctl/${f}"; then
      install -m 0755 "$tmp" "/usr/local/lib/certctl/${f}"
      changed=1
    fi
    rm -f "$tmp"
  done
  if ((changed)); then
    msg_ok "Updated certctl helper scripts"
  else
    msg_ok "certctl helper scripts are up to date"
  fi
  # Debian packages aren't upgraded here: unattended-upgrades handles security updates.
  exit
}

function update_script() {
  header_info
  check_container_storage    # warns if the CT's disk is nearly full
  check_container_resources  # warns if CPU/RAM are below var_cpu/var_ram
  run_os_update              # -> update_deb_based
  exit
}

# --- Build (runs on the host) ----------------------------------------------------------
start            # menu (Default / Advanced / ...); inside a container it runs update_script instead
build_container  # creates the CT, runs install/certs-install.sh in it, then the post-install hook
description      # sets the CT's notes in the Proxmox GUI

# Closing output. No credentials here; certs has no web UI, so point to certctl.
msg_ok "Completed successfully!\n"
echo -e "${CREATING}${GN}${APP} setup has been successfully initialized!${CL}"
echo -e "${INFO}${YW}Host setup log: ${BGN}/var/log/community-scripts/post-install-${CTID}.log${CL}"
echo -e "${INFO}${YW}Manage certificates from this Proxmox host with:${CL}"
echo -e "${TAB}${BGN}certctl status${CL}  ${BGN}certctl add${CL}  ${BGN}certctl help${CL}"
