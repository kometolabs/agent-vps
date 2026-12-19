# Repository guide for coding agents

This file is for agents working in the agent-vps repository. For instructions that are installed onto agent servers, see [`agent-home/AGENTS.md`](agent-home/AGENTS.md); that file is a shipped server artifact, not a contributor guide.

## Releasing

Read [`RELEASE.md`](RELEASE.md) before preparing, tagging or publishing a release. It defines the fork release model, versioning, validation requirements and the exact push commands.

Key points:

- Fork releases are tagged `agent-vX.Y.Z`, independently of upstream tags such as `v2.0.0`.
- Never push with `--tags`. This clone contains upstream tags, so push only the specific fork tag.
- Do not push commits or tags, create GitHub releases or perform other remote writes without the user's explicit approval in their current message. Fetching from a remote over SSH also requires explicit consent.

## Repository layout

- `harden.sh`, `tests/run-tests.sh` and `CHANGELOG.md` belong to upstream and are never edited in this fork.
- `setup-agent-server.sh`, `install-agent-tools.sh`, `agent-home/`, `tests/run-agent-tests.sh`, `README.md` and `CHANGELOG-agent.md` contain the fork's additions and documentation.
- Record fork changes in `CHANGELOG-agent.md` under `## [Unreleased]`, following Keep a Changelog.
- Keep fork-specific agent setup downstream. If a change is a general fix to upstream's hardening script, raise or submit it upstream rather than modifying `harden.sh` locally.

## Development checks

Run both test suites after changes:

```bash
bash tests/run-tests.sh        # harden.sh, unchanged from upstream
bash tests/run-agent-tests.sh  # setup-agent-server.sh and install-agent-tools.sh
```

Both run shellcheck when installed, syntax checks and regression tests as a regular user, without network access. Validate changes in a disposable Ubuntu 26.04 VM before a release, as required by the README and `RELEASE.md`.
