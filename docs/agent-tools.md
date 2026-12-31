# Agent tool reference

See the [README](../README.md#set-up-herdr-and-the-agents) for installation and first login, and [operations](operations.md) for maintenance and recovery.

## Installation behavior

Temporary files go under `~/.cache/install-agent-tools` by default (or `$XDG_CACHE_HOME/install-agent-tools` when set). The script passes that location to vendor installers as `TMPDIR`, so their downloads use it too. An explicit `TMPDIR` overrides the default.

Each tool comes from its vendor's official installer or package and lands in `agent`'s home, without sudo. The script refuses to run as root, as an account that can use sudo, or as one in an administrator or Docker group, because every agent runs with the access of the account it is installed in. Tools already installed are skipped. Claude Code, Codex, OpenCode and Pi also update themselves.

## Shared instructions

The setup copies [agent-home/](../agent-home/) into `agent`'s home. Its [AGENTS.md](../agent-home/AGENTS.md) describes the available tools, resource limits, rootless Docker, preview ports, and rules for documentation, browser use, npm package audits, external actions, Codex commands, and GitHub access.

`~/.codex/AGENTS.md`, `~/.config/opencode/AGENTS.md` and `~/.pi/agent/AGENTS.md` link to `~/AGENTS.md`; `~/.claude/CLAUDE.md` imports it. All four agents read these instructions in every project. The files belong to `agent`; add your own notes to `~/AGENTS.md`.

## Beads

[Beads](https://github.com/gastownhall/beads) (`bd`) tracks issues in each project's `.beads/`. The installer adds its skill for each installed agent:

| Agent | Skill | Session hooks |
| --- | --- | --- |
| Claude Code | `~/.claude/skills/beads` | `~/.claude/settings.json` |
| Codex | `~/.agents/skills/beads` | `~/.codex/hooks.json` |
| OpenCode | `~/.agents/skills/beads` | None; OpenCode loads the skill when needed |
| Pi | `~/.agents/skills/beads` | None; Pi loads the skill when needed |

Codex, OpenCode and Pi share the copy in `~/.agents/skills`, which all three read. A second copy in OpenCode's or Pi's own skills folder would collide with it, so the installer removes the ones earlier runs put in `~/.config/opencode/skills/beads` and `~/.pi/agent/skills/beads`.

Claude Code and Codex hooks load `bd prime` at session start and after compaction in projects that use Beads. Every installer run refreshes the hooks and skills without adding Beads' workflow to the agents' instruction files. It runs `bd setup` in a scratch home instead of using `bd setup --global`, which would write that workflow into the instruction files.

The installer sets `BEADS_ACTOR` to `claude` in the `env` section of `~/.claude/settings.json`, and to `codex` in `[shell_environment_policy.set]` in `~/.codex/config.toml`. This lets Beads distinguish their claims even though both run as `agent`. Existing values are preserved; `bd` in your own terminal still uses your Git name.

Anonymous usage metrics are disabled; `bd metrics on` enables them. Start Beads in a project with `bd init --skip-agents` to leave its `AGENTS.md` unchanged.

### Known compatibility issue: bd 1.4.0

The amd64 release requires x86-64-v3 (AVX2), unlike 1.3.4, because of a regression in linked C code ([#8779](https://github.com/gastownhall/beads/issues/8779)). Some VMs hide these CPU features, including Proxmox's default CPU type. `ld.so --help | grep x86-64-v3` shows `supported` when available.

Without those features, the installer reports Beads as FAILED instead of leaving a binary that cannot start. Run `install-agent-tools --only beads --update` once a fixed release is available.

## mise

[mise](https://mise.jdx.dev) installs language runtimes and CLI tools per user and per project, without sudo: Node, Python, Go and more. Node LTS and [uv](https://docs.astral.sh/uv/) become the defaults, and `~/.bashrc` gets mise's activation line, so a terminal opened afterwards has the versions each project asks for. `~/AGENTS.md` tells the agents to pin a project's versions with `mise use`.

## Pi

[Pi](https://pi.dev) is an extensible coding agent. Its managed installer pins dependencies and places `pi` in `~/.pi/agent/bin`; `install-agent-tools` links it into `~/.local/bin` for every shell. Run `pi`, then `/login` to connect a provider and `/model` to choose a model. `pi update` updates it, as does `install-agent-tools --only pi --update`.

## agent-browser

[agent-browser](https://agent-browser.dev) lets agents open, click through and screenshot pages. It is installed with mise's Node into `~/.local`, as its native binary, so it runs without Node on PATH. It drives Chrome's headless shell, which the setup script installs in `/opt/chrome-headless-shell` and a daily timer keeps current. `install-agent-tools` names it as `executablePath` in `~/.agent-browser/config.json`, unless that file already names a browser. `agent-browser install` would download a Chrome that can't start its sandbox here.

## Context7

[context7](https://context7.com) is a hosted MCP server with current library docs, registered with Claude Code, Codex, OpenCode and Pi. It works without an account at low rate limits, which every agent on the server shares. For higher limits, sign up at [context7.com/dashboard](https://context7.com/dashboard?tab=settings), create a free API key, and paste it when `install-agent-tools` asks; Enter skips it. To add or change the key later: `install-agent-tools --only context7 --update`.

### Pi configuration

For Pi, registration uses `pi mcp add context7 --url`, which updates `~/.pi/agent/mcp.json` without connecting to the server. Status checks read that file directly with jq, so they need no network access. Without a new key, an existing registration and its credentials are left untouched.

### OpenCode configuration

For OpenCode, registration uses `opencode mcp add --global`. Status checks read the global configuration sources from `opencode --standalone debug config`, using jq (installed by the server setup) to inspect its JSON output. A fresh temporary server reads the saved config without relying on the MCP listing, which can be empty during startup. OpenCode handles its JSON/JSONC files and preserves comments; registration does not start an OAuth login. Without a new key, an existing registration is left untouched. If both global `opencode.json` and `opencode.jsonc` exist in `~/.config/opencode` (respecting `XDG_CONFIG_HOME`), consolidate them into one file before changing the registration: the CLI writes JSON first, while JSONC takes precedence when OpenCode loads them. The script refuses that ambiguous write.

## depguard

[depguard](https://depguard.dev) audits npm packages for known malware and supply-chain risk. Its MCP server is registered with Claude Code, Codex, OpenCode and Pi by default, with the pinned command `~/.local/bin/mise -C ~ exec node@lts -- npx -y depguard-cli@1.28.0 --mcp` (with `~` written out as the home directory). Pinning avoids running whatever version is newest; no API key or account is needed. To move to the version the installer pins, run `install-agent-tools --only depguard --update` (or `--update` for every tool).

The agents start the server with the PATH they inherited, and mise's Node is on PATH only in shells that ran mise's activation from `~/.bashrc`. Calling mise by its full path makes the server start however the agent was launched, with Node LTS. `-C ~` runs it in the home directory rather than the project, because `mise exec` trusts the config it loads and would otherwise run a project's mise hooks and env scripts at every session start.

`~/AGENTS.md` tells agents to check every npm package with `depguard_guard` before installing it, and to check lock files with `depguard_audit_project`. Both answer `allow`, `warn` or `block`: the agent goes ahead on `allow` and tells the user about any vulnerabilities in the reasons, asks the user on `warn`, and doesn't install on `block`. `depguard_guard` answers `warn`, not `block`, for critical and high vulnerabilities. `depguard_audit_project` blocks only known malware and warns about a suspicious install script or anything it couldn't check, such as a missing or broken lock file. Critical and high vulnerabilities are its first reason but leave it at `allow`, because the project already uses those versions and stopping `npm ci` wouldn't fix them. With a lock file it checks development dependencies in full, since an install brings them too. Its answer needs depguard 1.28.0 or later; 1.27.0 returns findings only. Registration uses `claude mcp add`, Codex's config file, `opencode mcp add --global`, and `pi mcp add` respectively. OpenCode's existing-config conflict check and Pi's malformed-config check apply to depguard as they do to context7. Status checks for Claude Code and Codex use their `mcp get` commands; OpenCode and Pi are checked offline from their persisted config files.

## Codex command approvals

Codex's `workspace-write` sandbox has no network access, including localhost sockets, and keeps `.git` read-only. Docker, agent-browser, `ss`, Git worktree operations, remote queries, dev servers, tests that open sockets, and installs need to run outside it. Without an approval rule, an unattended agent waits for you to approve these commands.

When Codex is selected, `install-agent-tools` writes `~/.codex/rules/agent-vps.rules`, allowing Docker, agent-browser, `ss`, `git worktree add`, `git worktree remove`, and `git ls-remote` without prompting. Every installer run replaces this file.

Each rule allows every command that starts with its words, such as `docker` or `git worktree add`, so it ends before the paths, container names, browser sessions and ports that change from run to run. Commands a project needs, such as `mise exec -- pnpm`, go in `~/.codex/rules/default.rules`, where Codex also saves the commands you approve for good; check what it saved there, and cut a rule that ends in a path, ID or port back to the words before it.

Codex checks no rule for a command with a `VAR=value` prefix, redirection, `$(...)` or a heredoc, so approve those once, never for good; `~/AGENTS.md` tells Codex to avoid them. `codex execpolicy check --rules ~/.codex/rules/agent-vps.rules -- docker ps` shows what a command gets. Codex reads its rules when a session starts.

## GitHub access

Use GitHub CLI (`gh`) with an account dedicated to the agents. [GitHub's terms](https://docs.github.com/en/site-policy/github-terms/github-terms-of-service) allow one free machine account next to your personal one. Add it as a collaborator with write access to only the repositories the agents work on (**Settings > Collaborators** in each; in an organization it becomes an outside collaborator), and accept each invitation while signed in as it. Removing it from a repository ends the agents' access there. Its pushes, pull requests, and comments carry its name, so GitHub notifies you of them and it can request your review.

### Create a token and log in

Signed in as that account, create a [personal access token (classic)](https://github.com/settings/tokens/new) with an expiry date and the scopes `repo` and `read:org`, the minimum `gh` accepts; add `workflow` only if agents change files in `.github/workflows`. A fine-grained token won't do: those can't reach repositories where their account is a collaborator. A classic token reaches every repository its account can, which for this account means only the ones you added it to. An organization can block classic tokens (**Settings > Personal access tokens** of the organization); allow them there if its repositories are out of reach. Then, as `agent`:

```bash
gh auth login --with-token     # paste the token, press Enter, then Ctrl-D
gh auth setup-git              # git push and pull over HTTPS use gh's login
git config --global url."https://github.com/".insteadOf git@github.com:   # SSH URLs use HTTPS too
git config --global user.name "<the account's name>"
git config --global user.email "<its no-reply address from github.com/settings/emails, signed in as it>"
gh auth status
```

### HTTPS and credential storage

Clone with `gh repo clone <owner>/<repo>`, which uses HTTPS. `agent` has no SSH keys, so `git clone git@github.com:...`, the SSH URL GitHub's Clone button offers, would fail with `Permission denied (publickey)`; the `insteadOf` line switches such URLs to HTTPS, submodules' included. gh keeps the token in plain text in `~/.config/gh/hosts.yml`, where every agent can read it, which is why its account should reach only the repositories you picked. Before it expires, create a new one and run `gh auth login --with-token` again. If `gh` is already logged in as you, run `gh auth logout` before logging in as the new account, then delete your old token on GitHub. `~/AGENTS.md` lets agents read, commit and push, and tells them to ask before anything else that writes to GitHub, such as pull requests, issues and comments.

### Using your own account

Without a second account, a [fine-grained token](https://github.com/settings/personal-access-tokens/new) of your own, with **Repository access: Only select repositories** and **Contents: Read and write**, is enough for committing and pushing. Whatever agents do on GitHub is then done as you, though: GitHub doesn't notify you of your own pull requests or let you review them.

## Manual installation

For servers without `install-agent-tools`, first [install the script](operations.md#changing-things-later) as `app`. You can also install the agents manually, as `agent`:

```bash
curl -fsSL https://claude.ai/install.sh | bash
curl -fsSL https://chatgpt.com/codex/install.sh | sh
# OpenCode's installer updates ~/.bashrc; link it into ~/.local/bin for all shells
curl -fsSL https://opencode.ai/v2/install | bash
mkdir -p ~/.local/bin && ln -sfn ~/.opencode/bin/opencode ~/.local/bin/opencode
# Pi's managed installer pins dependencies; link it into ~/.local/bin for all shells
curl -fsSL https://pi.dev/install.sh | sh
ln -sfn ~/.pi/agent/bin/pi ~/.local/bin/pi
```
