CLAUDE.md: homelab-scripts

Personal Proxmox VE scripts in the community-scripts layout, running on their engine (build.func from community-scripts/core). The repo is public, and Proxmox hosts run its files as root: on the host at install time, and inside containers on every update. Write every line with that in mind.

The engine changes often. Before writing or reviewing a script, check the current upstream docs (links at the end) and one or two recent upstream scripts of the same kind. If this file and upstream disagree, follow upstream and update this file.

Layout
ct/<app>.sh required runs on the host: menu, resources, update_script
install/<app>-install.sh required runs inside the new container
tools/<app>/... optional only for what the engine can't do (e.g. a host-side tool)
docs/<app>.md required what it does, prerequisites, firewall needs, usage
README.md index: one line per script + how to install (from the tool's latest release tag) + security notes
CHANGELOG.md one section per tool release, Unreleased on top
CONTRIBUTING.md branches, commit messages, versions, releases, GitHub settings
.github/ CI only (workflows, scripts/check.sh, scripts/release-check.sh); hosts never fetch it
APP="My App" → the engine derives NSAPP=myapp (lowercase, spaces removed). The files must be ct/myapp.sh and install/myapp-install.sh. If the file name needs a dash that APP lacks, set NSAPP="my-app" and var_install="${NSAPP}-install" right after variables.
One app per pair of files. No shared helper scripts of our own between apps (.github/scripts is dev tooling, not a runtime helper).
Every tool and app has its own SemVer version in one line: VERSION="X.Y.Z" in tools/<tool>/<tool>.sh (shown by -V/--version), <meta name="version" content="X.Y.Z"> in tools/<tool>/index.html, # Version: X.Y.Z in the header of ct/<app>.sh. New ones start at 0.1.0.
Host-only tools (no container, e.g. pve-shell): tools/<tool>/<tool>.sh + docs/<tool>.md + README section. Standalone like upstream's tools/pve/*.sh (no engine; own msg_* helpers), run as root on the host with bash -c "$(curl ...)" [args]. Arguments for every choice. With a terminal and no argument, ask with whiptail dialogs (the community-scripts look) when whiptail is installed, plain read prompts from /dev/tty otherwise (and with --plain). Without a terminal, a safe default (do less) or stop. Progress as coloured msg_* lines, with a small standalone spinner for slow steps (drawn on /dev/tty, only when stdout is a terminal). Idempotent, with an uninstall. Changes inside containers only via pct push/pct exec, POSIX sh there (CTs may be Alpine), running CTs only.
Web tools (e.g. desec-token-web): tools/<tool>/index.html, one self-contained file (no framework, no external scripts or styles, no build step) + docs/<tool>.md + README section. The browser talks to the service's API directly. Content-Security-Policy in a meta tag: script pinned by sha256, connect-src only the service (plus 127.0.0.1/localhost for the test mock). Secrets in memory only (no storage, cookies or URLs); API data inserted as text, never as HTML. Logic without DOM in a "core" block, tested in Node against a mock in tools/<tool>/test/ (which also checks the CSP hash; --fix updates it). Testing goes at the end of the docs, short.
Portable tools (not Proxmox-specific, e.g. desec-token): same layout and style, but no root, no Proxmox commands, bash 4.4+ with only common tools (curl, jq). Same dialog rule: whiptail is optional there (missing on macOS and minimal systems), so the read fallback must work on its own. Nothing installed means no uninstall. An offline test may live in tools/<tool>/test/ (a mock server and a run.sh); never against real accounts.
Container script: ct/<app>.sh

Keep it linear: declare, call the engine, define update_script. Template:

bash
#!/usr/bin/env bash
\_CS_DEFAULT_URL="https://raw.githubusercontent.com/abafdez/homelab-scripts/main"
\_cs_boot="${COMMUNITY_SCRIPTS_CORE_DIR:-$(dirname "${BASH_SOURCE[0]}")/../../core}/core/build.func"
source "$\_cs_boot" 2>/dev/null || source <(curl -fsSL "${COMMUNITY_SCRIPTS_CORE_URL:-https://raw.githubusercontent.com/community-scripts/core/main}/core/build.func")

# Copyright (c) 2026 abafdez

# Author: abafdez

# License: MIT | https://github.com/abafdez/homelab-scripts/raw/main/LICENSE

# Source: <upstream website> | Github: <upstream repo>

# Version: 0.1.0

APP="MyApp"
var_tags="${var_tags:-<tag>}"
var_cpu="${var_cpu:-1}"
var_ram="${var_ram:-512}"
var_disk="${var_disk:-2}"
var_os="${var_os:-debian}"
var_version="${var_version:-13}"
var_arm64="${var_arm64:-yes}"          # only if verified on arm64; otherwise leave the line out
var_unprivileged="${var_unprivileged:-1}"

header_info "$APP"
variables
color
catch_errors

function update*script() {
header_info
check_container_storage
check_container_resources
if [[! -d /opt/myapp]]; then
msg_error "No ${APP} Installation Found!"
exit
fi
if check_for_gh_release "myapp" "owner/repo"; then
msg_info "Stopping Service"
systemctl stop myapp
msg_ok "Stopped Service"
create_backup /opt/myapp/.env
CLEAN_INSTALL=1 fetch_and_deploy_gh_release "myapp" "owner/repo" "prebuild" "latest" "/opt/myapp" "myapp*\*_linux_$(arch_resolve).tar.gz"
restore_backup
msg_info "Starting Service"
systemctl start myapp
msg_ok "Started Service"
msg_ok "Updated successfully!"
fi
exit
}

start
build_container
description

msg_ok "Completed successfully!\n"
echo -e "${CREATING}${GN}${APP} setup has been successfully initialized!${CL}"
echo -e "${INFO}${YW}Access it using the following URL:${CL}"
echo -e "${GATEWAY}${BGN}https://${IP}:<port>${CL}"

Rules:

_CS_DEFAULT_URL is the line that makes the engine fetch install/<app>-install.sh from this repo. Keep it exactly as above; don't edit other URLs to point at this repo. Users pin a tag by setting COMMUNITY_SCRIPTS_URL themselves (see Releases).
Every var__ uses the "${var_x:-default}" form, so users can override it. Size resources to what the app really needs: update_script checks them again on every update.
Optional capability lines only when needed: var_gpu, var_tun, var_fuse, var_nesting="${var*nesting:-0}" (nesting is on by default). Keep containers unprivileged unless there's no alternative, and say why in a comment and in docs/<app>.md.
A value the install script needs from the user must be exported here (export var_myapp_x="${var_myapp_x:-}"), or it won't reach the container.
No pct, qm or incus in this file, and no other functions apart from update_script (and update*<family> for run_os_update). No extra traps, no downloading _.func files.
update*script ends every path with exit. All update work goes inside the check_for*_ if, so an up-to-date container is left alone. Helpers that print their own messages (fetch*and_deploy*_, setup\_\*, create_backup) are not wrapped in msg_info/msg_ok.
Never print credentials in the closing output. Print the real scheme and port.
Install script: install/<app>-install.sh
bash
#!/usr/bin/env bash

# Copyright (c) 2026 abafdez

# Author: abafdez

# License: MIT | https://github.com/abafdez/homelab-scripts/raw/main/LICENSE

# Source: <upstream website> | Github: <upstream repo>

source /dev/stdin <<<"$FUNCTIONS_FILE_PATH"
color
verb_ip6
catch_errors
setting_up_container
network_check
update_os

msg_info "Installing Dependencies"
$STD apt install -y \
 pkg-one \
 pkg-two
msg_ok "Installed Dependencies"

fetch*and_deploy_gh_release "myapp" "owner/repo" "prebuild" "latest" "/opt/myapp" "myapp*\*_linux_$(arch_resolve).tar.gz"

msg_info "Configuring MyApp"

# config files: one heredoc each; generated secrets with random_password, saved to ~/myapp.creds

msg_ok "Configured MyApp"

msg_info "Creating Service"
cat <<EOF >/etc/systemd/system/myapp.service
...
EOF
systemctl enable -q --now myapp
msg_ok "Created Service"

motd_ssh
customize
cleanup_lxc

Rules:

The seven bootstrap lines and the three closing lines are fixed, in that order. Helpers exist only after update*os.
Never download releases with raw curl/tar. Use fetch_and_deploy_gh_release (or the \_gl*, _codeberg_, _tag, \_branch, \_from_url variants). Its first argument must match the one in check_for_gh_release, because it writes the version stamp ~/.<app>. Use $(arch_resolve) in asset patterns. To stay on a major version, pass a tag prefix (e.g. "v5.") to both calls.
Don't install curl, sudo, mc, gnupg2 or jq: the engine already did. One package per line.
Every step gets its own msg_info/msg_ok pair; noisy commands get $STD. Let failures fail: || true only for truly optional steps.
Asking the user: read the exported var_\* first and ask only when it's empty. Inside the container the engine treats every menu mode as unattended, so prompt_input, prompt_password, prompt_confirm and prompt_select return their default at once: fine for optional values. For a required value (a secret that mustn't go in a var_\*, which the engine saves in the host's app defaults) use read -r -s -t <timeout> from /dev/tty, as upstream's newt-install.sh does, and carry on cleanly without it. Prompts always time out, so an install never hangs. Secrets the user types (API tokens) go to a 0600 file and are never echoed or logged.
Generated credentials go to ~/<app>.creds. Nothing secret is hardcoded, and nothing is printed at the end.
The install script never touches the host: no pct, no host paths.
Host-side work

The engine doesn't let container scripts touch the host. When an app genuinely needs host-side setup (bind mounts, host services, pvenode):

Put the host logic in a tool under tools/<app>/, documented in docs/<app>.md.
Run it after the build through the engine's post-install hook, var*post_install=/absolute/path. The engine runs it on the host with APP, NSAPP, CTID, IP, HN, STORAGE and BRG set, and logs to /var/log/community-scripts/post-install-<CTID>.log. Assume no terminal: take every value from var*\*/env, make it idempotent (it runs again if a container is recreated), and exit non-zero with a clear message on failure.
Repo-wide rules
Nothing personal or secret in the repo: no real domains (use example.com), no LAN IPs or host names, no tokens, no e-mail addresses. Defaults must work for anyone, or ask.
Values the user must supply: scripts find them or prompt for them. Docs list them before any command, never hidden inside one.
Proper network practice: unprivileged containers, no SSH server unless the user chose it in the menu, least resources, and every outbound destination and port the container needs listed in docs/<app>.md (for block-by-default firewalls). Flag anything that's a homelab shortcut rather than sound practice.
LF line endings (enforced by .gitattributes); scripts committed as executable (git update-index --chmod=+x).
Bash: quote everything, [[]], $(...), no eval. Must pass bash -n; run shellcheck when available.
Git remotes and clone commands use SSH: git@github.com:abafdez/homelab-scripts.git.
Git workflow (details in CONTRIBUTING.md): never commit to main. Work on a branch named <type>/<tool>-<topic> (feat, fix, docs, refactor, test, chore, ci), commit with Conventional Commits scoped to the tool (fix(pve-shell): ...; ! for breaking), open a PR, squash-merge after CI passes.
Testing
.github/scripts/check.sh: bash -n, shellcheck, LF, executable bits and every tools/*/test (CI runs the same on each PR).
Push a branch and run it on a test host from that branch. Both lines are needed, or the install script comes from main:
bash
export COMMUNITY_SCRIPTS_URL=https://raw.githubusercontent.com/abafdez/homelab-scripts/<branch>
bash -c "$(curl -fsSL "$COMMUNITY_SCRIPTS_URL/ct/<app>.sh")"

Add dev*mode=keep,trace to keep a failed container and see every command. Install log inside it: /root/.install-\*.log. 3. Test update inside the container twice: once with an update available, once without. The second run must change nothing. 4. Test an unattended run with the var*\* values set and no terminal.

Releases
Per tool, tag <tool>/vX.Y.Z (SemVer for our script, not the upstream app). MAJOR: users must change something (option removed/renamed, default or parsed output changed, new requirement, CT needs recreating); MINOR: new compatible feature; PATCH: fixes. Steps, in the branch: bump the version line, move the tool's CHANGELOG.md entries from Unreleased to "## <tool> X.Y.Z - YYYY-MM-DD", point the tool's URLs in README.md and docs/<tool>.md at refs/tags/<tool>/vX.Y.Z, run .github/scripts/release-check.sh <tool>/vX.Y.Z. After the merge, tag main (git tag -a) and push the tag; the release workflow checks it and publishes the GitHub release. Never move or delete a pushed tag; fix with a new patch release. The repo-wide v0.2.0 tag is legacy (removed certs app).
Users install from a tag: COMMUNITY_SCRIPTS_URL=https://raw.githubusercontent.com/abafdez/homelab-scripts/refs/tags/<tool>/vX.Y.Z plus the curl of ct/<app>.sh from the same URL (both, or the install script comes from main via _CS_DEFAULT_URL). The container's update then stays on that tag.
New script checklist
[ ] APP, ct/<nsapp>.sh and install/<nsapp>-install.sh agree
[ ] \_CS_DEFAULT_URL line, loader lines and header comment as in the template
[ ] Releases via fetch_and_deploy*_, update gated by check*for*_ with the same app name
[ ] User input: exported var*\* in ct, prompt*\* in install; secrets 0600, never logged
[ ] No pct/host access outside a documented tools/<app>/ post-install hook
[ ] docs/<app>.md: prerequisites, values to supply, firewall needs, usage; README index line
[ ] bash -n/shellcheck clean; branch test, update test (twice), unattended test
[ ] No personal data; LF; executable bits
[ ] Version line at 0.1.0; CHANGELOG.md entry; released with a tag, README pointing at it
Upstream references
Container scripts: https://community-scripts.org/docs/ct/detailed_guide
Install scripts: https://community-scripts.org/docs/install/detailed_guide
Helper functions: https://community-scripts.org/docs/contribution/helper_functions (full list: lib/API.txt in community-scripts/core)
Forge helpers (fetch_and_deploy*_, check*for*\*): https://community-scripts.org/docs/functions/forge
Running from a fork or branch: https://community-scripts.org/docs/guides/source_origin
Post-install hook: https://community-scripts.org/docs/tools/pve/post-install-hook-examples
Examples to copy from: https://github.com/community-scripts/ProxmoxVE (ct/, install/)
