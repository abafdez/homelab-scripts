# Changelog

Each tool has its own version ([Semantic Versioning](https://semver.org)) and is released with a tag `<tool>/vX.Y.Z`. Newest first; format based on [Keep a Changelog](https://keepachangelog.com). How versions are chosen: [CONTRIBUTING.md](CONTRIBUTING.md#versions).

Entries go under **Unreleased** as changes are merged, prefixed with the tool's name. A release moves its tool's entries into a new section `## <tool> X.Y.Z - YYYY-MM-DD`.

## Unreleased

## desec-token-web 2.0.0 - 2026-12-06

First tagged release.

### Added
- deSEC Token Manager: one self-contained page that shows, sets and live-tests what a deSEC API token may write (records, domains, types), its IP restriction and expiry.
- Content-Security-Policy pinning the page's script by sha256; secrets kept in memory only.

## desec-token 2.0.0 - 2026-12-06

First tagged release.

### Added
- Terminal tool for deSEC API token permissions: `--show`, `--allow`/`--deny DOMAIN/SUBNAME/TYPE`, `--acme`, `--dyndns`, subnet and expiry settings, `--dry-run`, and a live test with the token's own secret.
- whiptail dialogs when available, plain prompts otherwise; unattended use from scripts and CI.

## pve-shell 0.1.0 - 2026-12-06

First tagged release.

### Added
- Coloured "where am I" prompt and terminal title (`HOST`, `CT`, `VM`, `WSL`) for the Proxmox host and its running containers, with `install`, `uninstall` and `--cts`.

## Before per-tool versions

`v0.2.0` is the only repo-wide tag, from before this scheme. It holds the `certs` container and `certctl`, which have since been removed. It stays in place: published tags are never moved or deleted.
