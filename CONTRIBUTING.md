# Contributing: branches, versions and releases

How changes get from an idea to a tagged release. Script conventions (layout, templates, security rules) are in [CLAUDE.md](CLAUDE.md).

## Branches

`main` is protected: nothing is pushed to it directly, and it only moves through pull requests that pass CI. It always holds reviewed, working code, but users run **tags**, not `main`.

1. Branch off an up-to-date `main`, one branch per change:

   ```bash
   git switch main && git pull --ff-only
   git switch -c feat/desec-token-ttl
   ```

   Name: `<type>/<tool>-<topic>`, with the types below (`fix/pve-shell-alpine`, `feat/jellyfin`, `docs/readme-firewall`, `chore/ci-node`).
2. Commit as you go; run `.github/scripts/check.sh` before pushing.
3. Push and open a pull request. CI (`ci / check`) runs the same checks.
4. Test from the branch on a real host (see below).
5. **Squash-merge**, so each pull request becomes one commit on `main`. The branch is deleted automatically.

Keep branches short-lived: if `main` moved meanwhile, `git rebase main` and force-push your branch (only ever your branch).

### Commit messages and pull request titles

[Conventional Commits](https://www.conventionalcommits.org), with the tool as scope:

```
feat(desec-token): add --ttl
fix(pve-shell): keep the prompt in Alpine login shells
docs(readme): list firewall needs
chore(ci): pin actions/checkout
```

| Type | For | Usually means |
|---|---|---|
| `feat` | something new a user can use | minor release |
| `fix` | a bug fix | patch release |
| `docs` | docs only | no release needed |
| `refactor`, `test`, `chore`, `ci` | no change for users | no release needed |

A breaking change gets a `!` (`feat(desec-token)!: rename --acme to --cert`) and a `BREAKING CHANGE:` line in the body. The pull request title becomes the squash commit, so it follows the same form.

### Testing a branch on a host

Proxmox scripts: push the branch, then on a test host (both lines, or the install script comes from `main`):

```bash
export COMMUNITY_SCRIPTS_URL=https://raw.githubusercontent.com/abafdez/homelab-scripts/<branch>
bash -c "$(curl -fsSL "$COMMUNITY_SCRIPTS_URL/ct/<app>.sh")"
```

Host tools and scripts: the same URL with `tools/<tool>/<tool>.sh`. Container apps also get the update test (twice: with and without an update) and an unattended run, as listed in CLAUDE.md.

## Versions

Every tool, script and app has **its own** version, [SemVer](https://semver.org) `MAJOR.MINOR.PATCH`. The version is the version of *our script*, not of the upstream app it installs.

| Bump | When | Examples |
|---|---|---|
| MAJOR | users must change something | option removed or renamed, default changed, output that scripts parse changed, new requirement (bash version, package), a container app needs recreating |
| MINOR | new, backwards-compatible | new option, new menu entry, new optional setting |
| PATCH | fixes only | bug fix, clearer message, docs |

Below `1.0.0` anything may change; go to `1.0.0` once a tool has settled.

The version lives in one line of the tool, which the release check reads:

| Kind | File | Line |
|---|---|---|
| host tool / portable script | `tools/<tool>/<tool>.sh` | `VERSION="X.Y.Z"` (shown by `-V`/`--version`) |
| web tool | `tools/<tool>/index.html` | `<meta name="version" content="X.Y.Z">` |
| container app | `ct/<app>.sh` | `# Version: X.Y.Z` in the header |

Tags are `<tool>/vX.Y.Z` (`desec-token/v2.0.1`). URLs use the unambiguous form `refs/tags/<tool>/vX.Y.Z`.

## Releasing

A release can ride in the feature's pull request or be its own (`release/<tool>-X.Y.Z`). In the branch:

1. Bump the version line (table above).
2. In `CHANGELOG.md`, move the tool's entries from **Unreleased** into a new section `## <tool> X.Y.Z - YYYY-MM-DD` (newest first, grouped as Added / Changed / Fixed / Removed).
3. In `README.md` and `docs/<tool>.md`, change the tool's URLs to `refs/tags/<tool>/vX.Y.Z`.
4. Check:

   ```bash
   .github/scripts/release-check.sh <tool>/vX.Y.Z
   ```

After the pull request is merged, tag the merge commit straight away (until then, the README points at a tag that doesn't exist yet):

```bash
git switch main && git pull --ff-only
git tag -a <tool>/vX.Y.Z -m "<tool> X.Y.Z"      # -s instead of -a if you sign tags
git push origin <tool>/vX.Y.Z
```

The `release` workflow checks the tag again (on `main`, matching version, changelog, URLs) and publishes a GitHub release with the changelog section.

Rules:
- One tag per tool release; several tools released together get one tag each.
- A pushed tag is never moved or deleted. A bad release is fixed by the next patch release.
- Container apps installed from a tag keep updating from that tag; a new release is picked up by reinstalling from the new tag.

## One-time GitHub settings

Settings → General → Pull Requests:
- Allow **squash merging** only (default message: pull request title), untick merge commits and rebase merging.
- Tick **Automatically delete head branches**.

Settings → Rules → Rulesets → New branch ruleset, `main`:
- Target: default branch. Enforcement: active. Bypass: none.
- Restrict deletions; Block force pushes; Require linear history.
- Require a pull request before merging (0 approvals is fine when working alone).
- Require status checks to pass: `check` (from the `ci` workflow; it appears after the first run). Tick "Require branches to be up to date".

Settings → Rules → Rulesets → New tag ruleset, tags:
- Target: include by pattern `*/v*` and `v*`. Enforcement: active.
- Restrict updates; Restrict deletions. Optionally restrict creations, with yourself (Repository admin) as bypass.

Account: 2FA on. Optional: sign tags with your SSH key (`git config --global gpg.format ssh`, `git config --global user.signingkey ~/.ssh/<key>.pub`, `git config --global tag.gpgSign true`), and add the key on GitHub as a *signing* key so tags show as Verified.
