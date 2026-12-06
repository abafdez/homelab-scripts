<!-- Title: Conventional Commit with the tool as scope, e.g. "fix(desec-token): ...". It becomes the squash commit. -->

## What and why


## Checklist

- [ ] `.github/scripts/check.sh` passes
- [ ] Tested from this branch on a real host/browser (see CONTRIBUTING.md), including update and unattended runs where they apply
- [ ] `docs/<tool>.md` updated; `CHANGELOG.md` "Unreleased" entry added
- [ ] No personal data, real domains, LAN IPs or secrets
- [ ] Releasing with this PR: version bumped, CHANGELOG section dated, README/docs URLs moved to the new tag, `release-check.sh` passes
