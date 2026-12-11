# Changelog for the agent server

Changes this fork makes on top of [secure-ubuntu-server](https://github.com/kkomelin/secure-ubuntu-server). [`CHANGELOG.md`](CHANGELOG.md) is upstream's history of `harden.sh`, which this fork keeps unchanged.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/). Fork releases are tagged `agent-vX.Y.Z`, so they can't clash with upstream's tags.

## [Unreleased]

Based on secure-ubuntu-server 2.0.0.

### Added

- `setup-agent-server.sh`: runs `harden.sh` unchanged, then prepares the server for coding agents managed by herdr, in one run on a fresh Ubuntu 26.04 server:
  - An unprivileged `agent` account for herdr, Claude Code and Codex: no sudo, not in the docker group, no SSH keys, a home closed to other users, and no access to `app`'s home.
  - Resource limits on `agent`'s user slice (`MemoryMax=85%`, `CPUQuota` of 90% of all cores, `TasksMax=8192`, each overridable), checked in the kernel's cgroup files.
  - Rootless Docker for `agent`, with the cgroup controllers delegated for per-container limits.
  - Tailscale from its package repository, joined with a one-time tagged auth key and Tailscale SSH. An untagged server is logged out again and the run stops.
  - A neutral hostname, `agent-vps` or `TS_HOSTNAME`, set before Tailscale first starts and kept across reboots through cloud-init.
  - A check, run as `agent`, that it can't use sudo, reach a Docker socket, read `app`'s home, sudoers or backups, or change Tailscale settings.
- `install-agent-tools.sh`, copied to `/usr/local/bin/install-agent-tools`: installs and updates Claude Code, Codex, rtk and herdr-core as `agent` with each vendor's installer. It refuses root and any account that can use sudo, and hooks rtk into the installed agents.
- `tests/run-agent-tests.sh` for both scripts.
- README: the two accounts, the tailnet policy (Tailscale SSH as `agent` only; your devices reach the server on port 22, the SSH port, 443 and 3000-3999; the server can't connect to your devices), herdr, previews, credentials, recovery, a console-only root password and closing public SSH.

### Changed

- Compared with `harden.sh` alone: the public HTTP and HTTPS openings are removed, so only the SSH port is public, and the rootful Docker daemon and containerd are disabled.
- `SSH_PORT` can't be 22, which Tailscale SSH takes on the tailnet.
