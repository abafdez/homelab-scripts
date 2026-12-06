# pve-shell: "where am I" prompt for a Proxmox host and its containers

A host-side tool (no container of its own). It gives every shell a coloured tag, so a root shell on the Proxmox host never looks like one inside a container:

| Tag | Colour | Where |
|---|---|---|
| `HOST` | white on **red** | the Proxmox host (also bare metal in general): careful |
| `CT` | black on green | inside an LXC container |
| `VM` | black on yellow | inside a VM |
| `WSL` | black on blue | WSL on your PC |

```
 HOST pve1  root:/etc/pve#
 CT docker  root:/opt/stacks#
```

The terminal window/tab title shows the same (`[HOST] pve1`), so a tab tells you where it is before you even click it.

## How it works

- One prompt file, `/etc/profile.d/zz-homelab-prompt.sh`, works out at each shell start where it is running. The same file goes on the host and into containers.
- Login shells (SSH, the Proxmox web console, `su -`) read `/etc/profile.d/`. For non-login bash shells (`pct enter`, a new tmux pane) one marked line is appended to root's `~/.bashrc`.
- Plain POSIX sh, so it also works in Alpine containers (in login shells; their `pct enter` shell is non-login and has no `.bashrc`).
- Containers are changed from the host with `pct push` and `pct exec`. Only running ones can be changed; stopped ones are listed so you can run the tool again later.
- Safe to run again at any time: the file is rewritten, and the `.bashrc` line is never added twice.
- After `uninstall`, the shell you ran it in keeps its prompt until you open a new one (or run `exec bash -l`).

## Prerequisites

- Root shell on the Proxmox VE host. `whiptail` (installed on PVE by default) for the container checklist.
- Firewall: the host needs TCP 443 out to `raw.githubusercontent.com` to download the script. Containers need nothing.

## Values to supply

None are required. Optional arguments:

| Argument | Meaning |
|---|---|
| `install` | default: install on the host and in the containers you pick |
| `uninstall` | remove from the host and the containers you pick |
| `--cts all` | every running container, no questions |
| `--cts 101,105` | just these (must be running) |
| `--cts none` | host only |
| no `--cts` | a checklist of running containers, all ticked; without a terminal, host only |

## Usage (on the Proxmox host shell)

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/abafdez/homelab-scripts/refs/tags/pve-shell/v0.1.0/tools/pve-shell/pve-shell.sh)"
```

With arguments (the word `pve-shell` after the script is a placeholder for `$0`, then come the real arguments):

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/abafdez/homelab-scripts/refs/tags/pve-shell/v0.1.0/tools/pve-shell/pve-shell.sh)" pve-shell install --cts all
bash -c "$(curl -fsSL https://raw.githubusercontent.com/abafdez/homelab-scripts/refs/tags/pve-shell/v0.1.0/tools/pve-shell/pve-shell.sh)" pve-shell uninstall --cts all
```

To

Then open a new shell, or run `. /etc/profile.d/zz-homelab-prompt.sh` in the current one.

New containers don't get it automatically: run the tool again after creating some (only the new ones need ticking, re-applying is harmless).

## Files

| Where | What |
|---|---|
| host and CTs `/etc/profile.d/zz-homelab-prompt.sh` | the prompt (managed: overwritten on each run) |
| host and CTs `/root/.bashrc` | one line ending in `# homelab-scripts: pve-shell prompt` |

To change colours or layout, edit `prompt_file_content` in `tools/pve-shell/pve-shell.sh` and run it again. Edits made directly in the installed file are overwritten.

## Ideas for later

Candidates for this tool, roughly by usefulness for a host you only log into now and then:

1. **History that remembers**: bigger history, timestamps (`HISTTIMEFORMAT`), appended from every session instead of the last one closed winning. Answers "what did I run last time?" months later.
2. **Host login summary (MOTD)**: on login, list running/stopped CTs and VMs, storage use, pending updates, last backup result, certificate expiry (from `certctl status`).
3. **`ct` picker**: `ct` shows running containers by name and enters the one you pick (`pct enter` without looking up IDs); `ct docker` enters by name.
4. **Guard for destructive commands on the host**: `pct destroy`, `qm destroy`, `zfs destroy`, `rm -rf` on `/etc/pve` ask you to type the ID/name back first.
5. **Handy aliases** for the host: `ll`, `ports` (`ss -tulpn`), `logs <ctid>` (that CT's journal), `pveup` (update the host).
6. **New containers automatically**: a hook so containers built from these scripts get the prompt at creation (via `var_post_install`), instead of re-running the tool.
7. **tmux config** with the status bar in the same colour as the prompt tag.
