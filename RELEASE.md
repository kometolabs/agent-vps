# Releasing agent-vps

This repository is a downstream fork of [secure-ubuntu-server](https://github.com/kkomelin/secure-ubuntu-server). Releases here are fork releases, not upstream releases. This document is the checklist for cutting and publishing one.

## Release model

- Fork releases use their own version numbers and tags with the `agent-v` prefix, for example `agent-v1.0.0`, so they cannot clash with upstream tags such as `v2.0.0`.
- Each release notes the upstream version it is based on. The current base is recorded in [`CHANGELOG-agent.md`](CHANGELOG-agent.md).
- Fork changes are documented in [`CHANGELOG-agent.md`](CHANGELOG-agent.md). [`CHANGELOG.md`](CHANGELOG.md) is upstream's history and stays unchanged.
- Keep fork-specific features downstream. If a fix belongs in upstream's general-purpose hardening script, submit it upstream first when possible; do not silently fork `harden.sh`.
- `harden.sh` and `tests/run-tests.sh` are never edited in this fork, so upstream fixes merge cleanly.
- Never push with `--tags`. This clone holds upstream tags, including `v2.0.0`, and they must not land in the fork. Push only the specific fork tag.

## Versioning

Fork releases follow [Semantic Versioning](https://semver.org/):

- `MAJOR` for breaking changes to the setup contract or the server layout.
- `MINOR` for new supported tools, features or setup steps that are backward compatible.
- `PATCH` for fixes and documentation corrections.

The first fork release is expected to be `agent-v1.0.0`.

## Before releasing

1. Confirm you are on `main` with a clean working tree and review what is going into the release:

   ```bash
   git status
   git log --oneline --decorate -20
   git diff --check
   ```

2. Check whether upstream has newer changes since the base version. Fetching from upstream reaches GitHub over SSH, so ask for the user's explicit consent first. If fetching, review and merge deliberately, then re-run both test suites.

   ```bash
   git fetch upstream
   git log --oneline upstream/main
   git merge upstream/main   # only when picking up upstream changes
   ```

3. Run the full local test suite. Both scripts run shellcheck when available, syntax checks and regression tests as a regular user, without network access:

   ```bash
   bash tests/run-tests.sh
   bash tests/run-agent-tests.sh
   ```

   All checks must pass.

4. Validate on a disposable Ubuntu 26.04 VM as described in the README's Development section. This is required before a release, especially for changes to `setup-agent-server.sh`, `install-agent-tools.sh` or `agent-home/`. Record the validation in the README status note when it adds new coverage.

5. Confirm that `harden.sh`, `tests/run-tests.sh` and `CHANGELOG.md` remain unchanged from upstream.

## Prepare the release commit

1. Update [`CHANGELOG-agent.md`](CHANGELOG-agent.md):

   - Rename `## [Unreleased]` to `## [X.Y.Z] - YYYY-MM-DD`.
   - Add a fresh empty `## [Unreleased]` section above it.
   - Keep the upstream base version noted.
   - Add or update compare links at the bottom if the file uses them.
   - Make sure every user-visible change since the last tag is covered.

2. Update [`README.md`](README.md) where needed:

   - Remove `[in progress]` from the title for the first release.
   - Keep the status/validation note accurate.
   - Point the download instructions at the release tag for published releases, for example `REV=agent-vX.Y.Z`, rather than a floating `main` branch. Mention in release notes that users can pin a reviewed commit SHA instead.

3. Commit the release preparation:

   ```bash
   git add CHANGELOG-agent.md README.md
   git commit -m "docs: Prepare agent-vX.Y.Z release"
   ```

   The working tree must be clean before tagging.

## Tag and publish

1. Create an annotated tag (use `git tag -s` instead of `-a` if a signing key is configured):

   ```bash
   git tag -a agent-vX.Y.Z -m "agent-vX.Y.Z"
   git show --stat agent-vX.Y.Z
   ```

2. Pushing and creating a GitHub release write to the remote and require the user's explicit approval in their current message. Once approved, push `main` and only this tag:

   ```bash
   git push origin main
   git push origin agent-vX.Y.Z
   ```

3. Create the GitHub release for this tag, using notes from `CHANGELOG-agent.md`:

   ```bash
   gh release create agent-vX.Y.Z \
     --title "agent-vX.Y.Z" \
     --notes-file /path/to/release-notes.md
   ```

4. Verify the published release and its source archive point at the intended commit.

5. Never move or reuse a published tag. If a release is wrong, fix forward with a new patch release.

## Release notes template

```markdown
## Summary

One or two sentences describing the release.

Based on secure-ubuntu-server X.Y.Z.

## Added
- ...

## Changed
- ...

## Fixed
- ...

## Validation

- Local tests: `bash tests/run-tests.sh` and `bash tests/run-agent-tests.sh`
- Disposable Ubuntu 26.04 VM: what was exercised
- Real server, if applicable: what was verified

## Upgrade notes

Manual steps for servers set up with an earlier release, or "None".
```

## After release

- Keep new work under `## [Unreleased]` in `CHANGELOG-agent.md`.
- Confirm the release note's upstream base matches the next development cycle.
- Do not rewrite published release tags or force-push over a released commit.
