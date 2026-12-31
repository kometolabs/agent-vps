# Changelog for the agent server

Changes this fork makes on top of [secure-ubuntu-server](https://github.com/kkomelin/secure-ubuntu-server). [`CHANGELOG.md`](CHANGELOG.md) is upstream's history of `harden.sh`, which this fork keeps unchanged.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/). Fork releases are tagged `agent-vX.Y.Z`, so they can't clash with upstream's tags.

## [Unreleased]

## [1.5.1] - 2026-12-31

Based on secure-ubuntu-server 2.0.0.

### Changed

- The npm rule in `~/AGENTS.md` follows the `allow`, `warn` or `block` that `depguard_audit_project` answers since depguard 1.28.0, instead of mapping its findings to those answers, and no longer passes `includeDevDependencies: true`, which 1.28.0 does by default with a lock file. Critical and high vulnerabilities in a lock file no longer need the user's yes before `npm ci`: the agent goes ahead and reports them. Suggested by @mopanc in [mopanc/depguard#145](https://github.com/mopanc/depguard/issues/145#issuecomment-8252455481). Servers still on depguard 1.27.0 need `install-agent-tools --only depguard --update` first.

## [1.5.0] - 2026-12-31

Based on secure-ubuntu-server 2.0.0.

### Changed

- depguard is pinned to 1.28.0, from 1.27.0. `install-agent-tools --only depguard --update` moves an existing server to it.
- agent-browser drives Chrome's headless shell instead of Google Chrome. In tests a session took about 100 MiB less memory, with the same page rendering. `update-chrome-headless-shell`, which `setup-agent-server.sh` copies to `/usr/local/sbin`, installs the current Stable version from Chrome for Testing under `/opt/chrome-headless-shell`, with the libraries its `deb.deps` lists and an AppArmor profile that lets its sandbox create user namespaces. A daily systemd timer keeps it current. Chrome for Testing publishes no signatures, so the download relies on HTTPS from Google's storage. Headed mode and extensions are no longer available. `install-agent-tools` points agent-browser at the browser in `~/.agent-browser/config.json`. Existing servers can switch as `docs/operations.md` shows.

### Fixed

- Pi no longer warns of a `"beads"` skill collision at startup. `install-agent-tools` gave Pi its own copy of the Beads skill in `~/.pi/agent/skills`, but Pi also reads `~/.agents/skills`, where Codex's copy is. Codex, OpenCode and Pi now share the one in `~/.agents/skills`, and the installer removes the copies it put in `~/.pi/agent/skills/beads` and `~/.config/opencode/skills/beads`. Run `install-agent-tools --only beads` on existing servers.

## [1.4.0] - 2026-12-30

Based on secure-ubuntu-server 2.0.0.

### Changed

- The npm rule in `~/AGENTS.md` uses `depguard_guard`, which answers `allow`, `warn` or `block` for one package, instead of `depguard_audit` and `depguard_audit_bulk`. Lock files are checked with `depguard_audit_project`, development dependencies included, and its findings map to the same answers: malware blocks the install, and other risks need the user's yes.
- depguard is pinned to 1.27.0, from 1.26.1. `install-agent-tools --only depguard --update` moves an existing server to it.
- `~/AGENTS.md` says that a project's own Beads workflow, in its `AGENTS.md` or `.beads/PRIME.md`, overrides the generic one of the `beads` skill, which every installer run reinstalls.

## [1.3.1] - 2026-12-29

Based on secure-ubuntu-server 2.0.0.

### Fixed

- depguard's MCP server starts in agents launched outside an interactive shell. `install-agent-tools` registered it as a bare `npx`, which only resolves where `~/.bashrc` has put mise's Node on PATH. It now registers `~/.local/bin/mise -C ~ exec node@lts -- npx -y depguard-cli@1.26.1 --mcp` with Claude Code, Codex, OpenCode and Pi. `-C ~` keeps `mise exec` from trusting and running a project's mise config at every session start. Run `install-agent-tools --only depguard --update` on existing servers ([#7](https://github.com/kometolabs/agent-vps/issues/7)).

## [1.3.0] - 2026-12-28

Based on secure-ubuntu-server 2.0.0.

### Added

- `install-agent-tools` registers the [depguard](https://depguard.dev) MCP server with Claude Code, Codex, OpenCode and Pi by default. It runs the pinned `depguard-cli@1.26.1` through `npx` and needs no account or key. `agent-home/AGENTS.md` tells agents to audit every npm package with `depguard_audit`, or `depguard_audit_bulk` for several packages, in a subagent before installing it.

## [1.2.0] - 2026-12-26

Based on secure-ubuntu-server 2.0.0.

### Added

- `install-agent-tools` installs and updates [Pi](https://pi.dev) with its managed installer, links `pi` into `~/.local/bin`, registers Context7 with it, and installs its Beads skill. Pi also reads the shared `~/AGENTS.md` instructions through `~/.pi/agent/AGENTS.md`.

### Fixed

- Pi installs after mise and uses mise's Node in non-interactive shells, so a fresh server can install it without a system Node.js.

### Changed

- Simplified the README and moved detailed guidance to `docs/`.
- Added `docs/updates.md`, a rollout runbook for existing servers that maps which account, `app` or `agent`, performs each update step.

## [1.1.0] - 2026-12-20

Based on secure-ubuntu-server 2.0.0.

### Added

- OpenCode reads the agents' notes in every project through `~/.config/opencode/AGENTS.md`, a link to `~/AGENTS.md`, and `install-agent-tools` installs the Beads skill into `~/.config/opencode/skills/beads`, including when only OpenCode is selected.

### Changed

- README lists OpenCode alongside Claude Code and Codex throughout, including the manual install command and its `~/.local/bin/opencode` link, logout command, and agent notes setup.

## [1.0.0] - 2026-12-20

Based on secure-ubuntu-server 2.0.0.

### Added

- `setup-agent-server.sh`: runs `harden.sh` unchanged, then prepares the server for coding agents managed by herdr, in one run on a fresh Ubuntu 26.04 server:
  - An unprivileged `agent` account for herdr, Claude Code and Codex: no sudo, not in the docker group, no SSH keys, a home closed to other users, and no access to `app`'s home.
  - Resource limits on `agent`'s user slice (`MemoryMax=85%`, `CPUQuota` of 90% of all cores, `TasksMax=8192`, each overridable), checked in the kernel's cgroup files.
  - Rootless Docker for `agent`, with the cgroup controllers delegated for per-container limits.
  - Tailscale from its package repository, joined with a one-time tagged auth key and Tailscale SSH. An untagged server is logged out again and the run stops.
  - A neutral hostname, `agent-vps` or `TS_HOSTNAME`, set before Tailscale first starts and kept across reboots through cloud-init.
  - Google Chrome from Google's package repository, for agent-browser, checked by starting it headless as `agent`. The Chrome agent-browser downloads itself can't start its sandbox under Ubuntu 26.04's AppArmor user namespace restriction.
  - The GitHub CLI (`gh`) from GitHub's package repository, after checking its signing key against the SHA-256 GitHub publishes, and skipped with a warning when that or the installation fails. The README shows how to log it in as a GitHub account of the agents' own, a collaborator only on their repositories, with an expiring classic token: fine-grained tokens can't reach repositories where their account is a collaborator.
  - A check, run as `agent`, that it can't use sudo, reach a Docker socket, read `app`'s home, sudoers or backups, or change Tailscale settings.
- `install-agent-tools.sh`, copied to `/usr/local/bin/install-agent-tools`: installs and updates Claude Code, Codex, OpenCode (`opencode`), Beads (`bd`), herdr-core, mise with Node LTS and uv, and agent-browser as `agent` with each vendor's installer or package, and registers the hosted context7 MCP server with Claude Code, Codex and OpenCode, with an optional API key. It refuses root and any account that can use sudo, and hooks Beads into the installed agents.
  - Beads is hooked into Claude Code and Codex the same way, without its section in their instruction files: bd's hooks, which load `bd prime` in projects that use Beads, and bd's Beads skill. `bd setup` runs in a scratch home and only its hooks and skill are taken from there. bd's usage metrics are turned off. Each agent gets its own name in bd (`BEADS_ACTOR`: `claude` or `codex`), so their claims aren't recorded under the same git `user.name`.
  - Codex gets rules in `~/.codex/rules/agent-vps.rules` that let the commands its sandbox blocks run outside it without asking: `git worktree add` and `remove`, `git ls-remote`, Docker, agent-browser and `ss`. The file is replaced on every run; the rules Codex saves in `default.rules` are left alone.
- `agent-home/`, whose files `setup-agent-server.sh` copies to `agent`'s home as `agent`. Its `AGENTS.md` tells every agent what the server offers (no sudo, mise for runtimes, rootless Docker, previews on ports 3000-3999, HTTPS through `app`, the resource limits, the shared account) and five working rules: context7 for docs, agent-browser for the browser, no actions on other systems without the user's consent, commands Codex can match to its rules (no `VAR=value` prefix, redirection, `$(...)` or heredoc, and rules cut before paths, IDs and ports), and on GitHub only reading, committing and pushing without asking. `~/.codex/AGENTS.md` links to it and `~/.claude/CLAUDE.md` imports it, so Codex and Claude Code read it in every project.
- `tests/run-agent-tests.sh` for both scripts.
- OpenCode (`opencode`) to the tools `install-agent-tools.sh` installs: its native binary from `opencode.ai` into `~/.opencode/bin`, without sudo, linked into `~/.local/bin` and added to PATH in the shell's config files, and reported FAILED on a CPU it can't run on.
- README: the two accounts, the tailnet policy (Tailscale SSH as `agent` only; your devices reach the server on port 22, the SSH port, 443 and 3000-3999; the server can't connect to your devices), herdr, previews, credentials, recovery, a console-only root password and closing public SSH.

### Changed

- `install-agent-tools` uses the user's cache for temporary files by default and exports that location as `TMPDIR` for vendor installers. An explicit `TMPDIR` is respected. Download failures now report the destination and curl exit code, with guidance for local write failures.
- Compared with `harden.sh` alone: the public HTTP and HTTPS openings are removed, so only the SSH port is public, and the rootful Docker daemon and containerd are disabled.
- `SSH_PORT` can't be 22, which Tailscale SSH takes on the tailnet.

### Fixed

- `install-agent-tools` links OpenCode's binary into `~/.local/bin`, the folder the other agent tools use, so non-interactive shells that don't source `~/.bashrc` find it too. `--list`, context7 status and updates, and repeat runs now see OpenCode.

[Unreleased]: https://github.com/kometolabs/agent-vps/compare/agent-v1.5.1...HEAD
[1.5.1]: https://github.com/kometolabs/agent-vps/releases/tag/agent-v1.5.1
[1.5.0]: https://github.com/kometolabs/agent-vps/releases/tag/agent-v1.5.0
[1.4.0]: https://github.com/kometolabs/agent-vps/releases/tag/agent-v1.4.0
[1.3.1]: https://github.com/kometolabs/agent-vps/releases/tag/agent-v1.3.1
[1.3.0]: https://github.com/kometolabs/agent-vps/releases/tag/agent-v1.3.0
[1.2.0]: https://github.com/kometolabs/agent-vps/releases/tag/agent-v1.2.0
[1.1.0]: https://github.com/kometolabs/agent-vps/releases/tag/agent-v1.1.0
[1.0.0]: https://github.com/kometolabs/agent-vps/releases/tag/agent-v1.0.0
