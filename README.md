# Agent VPS Setup

> A fork of [secure-ubuntu-server](https://github.com/kkomelin/secure-ubuntu-server) that prepares a server for coding agents (Claude Code, Codex and OpenCode) managed by [herdr](https://herdr.dev). `harden.sh` is kept identical to upstream so its fixes merge cleanly; the agent setup lives in `setup-agent-server.sh`.

One run turns a fresh Ubuntu server into a place where coding agents can work on their own, reachable from herdr's desktop and phone apps over [Tailscale](https://tailscale.com), without giving the agents control of the server.

Run it once, first thing after creating your virtual server.

__Written for Ubuntu 26.04 LTS. Other releases, including 24.04, are refused.__

> Status: validated on a fresh Ubuntu 26.04 VM with a self-hosted [Headscale](https://github.com/juanfont/headscale) server in place of Tailscale's (install, account boundaries, resource limits, rootless Docker, network exposure, reboots, the agents' notes including OpenCode's link, Google Chrome with agent-browser, mise, Beads hooks and OpenCode's Beads skill, Codex rules, and the context7 registration with Claude Code, Codex and OpenCode), and on a real server with Tailscale's free Personal plan and herdr's desktop and phone apps (the tailnet policy, Tailscale SSH, HTTP and HTTPS previews, `install-agent-tools`, Claude Code and Codex in herdr, Beads hooked into both). Try it on a disposable server first.

## How it works

herdr runs every agent with the full access of the account it connects as; it is not a sandbox. So the server has two accounts, and the unprivileged one is the sandbox:

| Account | Used for | Can | Reached through |
| --- | --- | --- | --- |
| `app` | maintenance | everything (passwordless sudo) | `sshd` on your SSH port, with your GitHub SSH keys |
| `agent` | herdr, Claude Code, Codex, OpenCode, dev servers | only its own files, within resource limits | Tailscale SSH on the tailnet, no key needed |

- `agent` has no sudo, no access to Docker's root daemon, no SSH keys, and a home folder other users can't open. It can't read `app`'s files. Memory, CPU and process count for everything it runs are capped, so a runaway agent can't take the server down.
- `agent` gets [rootless Docker](https://docs.docker.com/engine/security/rootless/) for databases, Redis and headless browsers. Container root maps to `agent`, not to root. The rootful Docker daemon and containerd are disabled.
- Nothing is public except your SSH port. herdr, agents and web app previews are reached over your tailnet, and the tailnet policy decides what your devices can reach: Tailscale SSH as `agent` (port 22), `sshd` for `app` (your SSH port), previews (3000-3999) and HTTPS previews that `app` serves (443). The server can't open connections to your other devices.

## What it does

`setup-agent-server.sh` checks everything it can before changing anything, then:

- Runs [`harden.sh`](harden.sh) unchanged: package upgrade, the `app` user with your GitHub SSH keys, SSH on your port with key login only, UFW, Fail2ban, Docker, shared memory hardening. See [upstream](https://github.com/kkomelin/secure-ubuntu-server) for details.
- Renames the server to `agent-vps`, or `TS_HOSTNAME`, before Tailscale first starts. Providers' default names often give away the plan, RAM and data center, Tailscale keeps the OS hostname in the machine's details, and the machine name ends up in public certificate logs if you turn on HTTPS. cloud-init is told to keep the new name across reboots.
- Installs Tailscale from its package repository and joins your tailnet with Tailscale SSH, using a one-time tagged auth key. If the server comes up without a tag, it is logged out again and the script stops: an untagged server would match Tailscale's default SSH rule, which lets its owner log in as any user, root included.
- Creates the `agent` user and caps its user slice: `MemoryMax=85%`, `CPUQuota` of 90% of all cores, `TasksMax=8192`. It checks in the kernel's cgroup files that the limits are in force.
- Disables the rootful Docker daemon and containerd, and sets up rootless Docker for `agent`.
- Installs Google Chrome from Google's package repository for [agent-browser](https://agent-browser.dev), and checks that it starts headless as `agent`. The Chrome that agent-browser downloads itself can't start its sandbox here: Ubuntu's AppArmor lets only programs with a profile create the user namespaces the sandbox needs, and Ubuntu's profiles cover `/opt/google/chrome`. On architectures other than amd64 and arm64, Chrome is skipped with a warning, as it is when its installation fails.
- Installs the [GitHub CLI](https://cli.github.com) (`gh`) from GitHub's package repository, after checking its signing key against the SHA-256 GitHub publishes. If the key doesn't match or the installation fails, `gh` is skipped with a warning. You log it in as `agent` with a token of your choosing (see Log in once).
- Removes the public HTTP and HTTPS openings that `harden.sh` adds.
- Checks, as `agent`, that it can't use sudo, reach a Docker socket, read `app`'s home, sudoers or backups, or change Tailscale settings.
- Copies [`install-agent-tools.sh`](install-agent-tools.sh) to `/usr/local/bin/install-agent-tools`, which `agent` can run later to install Claude Code, Codex, OpenCode, mise, agent-browser and its other tools.
- Copies the files in [`agent-home/`](agent-home) to `agent`'s home. [`AGENTS.md`](agent-home/AGENTS.md) tells every agent what the server offers (no sudo, mise, rootless Docker, the preview ports, HTTPS, the resource limits) and a few working rules: context7 for docs, agent-browser for the browser, no actions on other systems without your consent, how Codex writes commands that run outside its sandbox, and what agents may do on GitHub. `~/.codex/AGENTS.md` and `~/.config/opencode/AGENTS.md` link to it and `~/.claude/CLAUDE.md` imports it, so Claude Code, Codex and OpenCode read it in every project.
- Leaves the reboot to you.

## Before you start: Tailscale

The free Personal plan is enough.

1. Create a [Tailscale account](https://login.tailscale.com/start) and install Tailscale on your laptop and phone, signed in to that account.
2. In the admin console, open **Access controls** and replace the policy with this one. Replace `20202` with the SSH port you will use.

   ```jsonc
   {
     "tagOwners": {
       "tag:agent-server": ["autogroup:admin"]
     },
     "grants": [
       // Your own devices keep reaching each other.
       { "src": ["autogroup:member"], "dst": ["autogroup:self"], "ip": ["*"] },
       // Your devices reach the agent server only on Tailscale SSH, sshd and previews (HTTPS on 443, HTTP on 3000-3999).
       { "src": ["autogroup:member"], "dst": ["tag:agent-server"], "ip": ["tcp:22", "tcp:20202", "tcp:443", "tcp:3000-3999"] }
       // No grant has tag:agent-server as its source, so the server can't connect to your devices.
     ],
     "ssh": [
       // Tailscale SSH lands only in the sandboxed agent account, never in app or root.
       { "action": "accept", "src": ["autogroup:member"], "dst": ["tag:agent-server"], "users": ["agent"] }
     ]
   }
   ```

   This replaces the default policy, which allows every device to reach every other one on every port. If you share the tailnet with other people or already have a policy, merge these rules into it instead, and make sure no other rule gives broader access to `tag:agent-server`: rules add up, so a broader one would still apply.
3. Optional, for HTTPS previews: in **DNS**, keep MagicDNS on and enable **HTTPS Certificates**. Certificates are recorded in public Certificate Transparency logs, so the first one for the server publishes `<server-name>.<your-tailnet>.ts.net`: the name, not access to the server. Pick `TS_HOSTNAME` with that in mind.
4. In **Settings > Keys**, generate an auth key: not reusable, with the tag `tag:agent-server`. Keep it at hand; it is needed once.

## Usage

> Your GitHub account must have at least one [SSH key](https://github.com/settings/keys) added; `harden.sh` installs those keys for `app`.

### 1. SSH into your fresh server as root

```bash
ssh root@your-server-ip
```

### 2. Download a revision you have reviewed

The setup script runs `harden.sh` from the same folder, so download the whole repository at one revision:

```bash
REV=agent-v1.1.0  # better: a commit SHA you have reviewed
curl -fsSL -o agent-vps.tar.gz "https://github.com/kometolabs/agent-vps/archive/${REV}.tar.gz"
mkdir agent-vps && tar -xzf agent-vps.tar.gz -C agent-vps --strip-components=1
cd agent-vps
less setup-agent-server.sh harden.sh
```

There is no `curl | bash` one-liner, because the script needs `harden.sh` next to it.

### 3. Optionally set environment variables

```bash
export GITHUB_USERNAME=your_username
export SSH_PORT=20202
```

The script asks for anything that isn't set. It asks for the Tailscale auth key without showing it; don't put the key on a command line, where it would land in your shell history. `SSH_PORT` defaults to `20202` and can't be 22, which Tailscale SSH takes on the tailnet, or 80 and 443.

Optional settings:

| Variable | Default | Meaning |
| --- | --- | --- |
| `TS_HOSTNAME` | `agent-vps` | The server's hostname and MagicDNS name, `<server-name>` below. Lowercase letters, digits and hyphens |
| `AGENT_MEMORY_MAX` | `85%` | Memory for everything `agent` runs: a share of RAM, bytes such as `6G`, or `infinity` |
| `AGENT_CPU_QUOTA` | 90% of all cores | CPU time as a percentage of one core, so `200%` is two cores |
| `AGENT_TASKS_MAX` | `8192` | Processes and threads, or `infinity` |

Running several servers: give each its own `TS_HOSTNAME`, for example `agents-1` and `agents-2`. With the default, every server is called `agent-vps` and Tailscale renames repeats to `agent-vps-1`, `agent-vps-2` in the order they join, so the tailnet name no longer matches the server's hostname. The tailnet policy applies to every server tagged `tag:agent-server`, and the servers can't reach each other. Each needs its own one-time auth key.

### 4. Run the setup script

```bash
bash setup-agent-server.sh
```

It prints `harden.sh`'s summary in the middle and its own at the end, with the server's MagicDNS name.

### 5. Check your logins before closing the root session

__Keep the root session open.__ From your laptop, with Tailscale connected, check all three logins. The first time, each asks you to accept the host key.

```bash
ssh -p 20202 app@your-server-ip          # admin, over the internet
ssh -p 20202 app@<server-name>           # admin, over the tailnet
ssh agent@<server-name>                  # agent, through Tailscale SSH
```

As `app`, `sudo -n true && echo "sudo works"` should print `sudo works`. As `agent`, `sudo -n true` should fail. If a login fails, check the tailnet policy and that your provider's firewall allows the SSH port. If you have lost the root session, use your provider's rescue system or root password reset.

### 6. Set a password for your provider's console

Your provider's web console is a virtual screen and keyboard: it asks for a password, and SSH keys don't work there. No account has one yet: `harden.sh` creates `app` without a password, and providers usually set none for root when the server is created with an SSH key. So the console can't be used for recovery until you set one. In the root session:

```bash
passwd
```

Use a strong, unique password and keep it in your password manager. It works only on the console, because SSH still refuses root logins and passwords. Log in once on your provider's console to check it. Anyone who can open that console controls the server through your provider account anyway, so protect the account with two-factor authentication.

### 7. Reboot when convenient

```bash
sudo reboot
```

After the reboot, `agent`'s rootless Docker starts on its own.

## Set up herdr and the agents

### Add the server to herdr

herdr's apps reach the server through `hc` (herdr-core) on the server, running as `agent`. From your laptop, with herdr installed:

```bash
hc machine add agent@<server-name> --name agents
```

It asks before copying `hc` to the server. You can also install it yourself as `agent`, with `install-agent-tools` (below) or `curl -fsSL https://releases.herdr.dev/core/install.sh | sh`. The desktop app's add-machine dialog takes the same target. On the phone, keep the Tailscale app connected and add the machine as `agent@<server-name>`.

herdr's server runs as a systemd user service of `agent`, within its resource limits, and keeps running when you disconnect, so agents keep working. A reboot stops it; the next connection starts it again, and agents that support it resume their sessions.

herdr terminals have the full user session environment. A plain `ssh agent@<server-name>` shell, which Tailscale SSH starts through `su`, lacks `XDG_RUNTIME_DIR`, so `systemctl --user` fails there until you run `export XDG_RUNTIME_DIR=/run/user/$(id -u)`. Docker works in both.

### Install the agent tools as `agent`

In a terminal on the server as `agent`, for example a herdr terminal:

```bash
install-agent-tools                       # Claude Code, Codex, OpenCode, Beads, herdr-core, mise, agent-browser, context7
install-agent-tools --only claude,codex,opencode   # or just some of them
install-agent-tools --list                # what is installed
install-agent-tools --update              # later: run the installers again
```

Temporary files go under `~/.cache/install-agent-tools` by default (or `$XDG_CACHE_HOME/install-agent-tools` when set). The script passes that location to vendor installers as `TMPDIR`, so their downloads use it too. An explicit `TMPDIR` overrides the default.

Each tool comes from its vendor's official installer or package and lands in `agent`'s home, without sudo. The script refuses to run as root, as an account that can use sudo, or as one in an administrator or Docker group, because every agent runs with the access of the account it is installed in. Tools already installed are skipped. Claude Code, Codex and OpenCode also update themselves.

- [Beads](https://github.com/gastownhall/beads) (`bd`) is an issue tracker for agents, kept in each project's `.beads/`. Every run hooks it into Claude Code and Codex, the same way for each, so they work alike, and installs its Beads skill for each installed agent (`~/.claude/skills/beads`, `~/.agents/skills/beads` and `~/.config/opencode/skills/beads`). Claude Code and Codex get bd's hooks, which load Beads' workflow (`bd prime`) at session start and after compaction in projects that use Beads (in `~/.claude/settings.json` and `~/.codex/hooks.json`); Beads has no OpenCode session hooks, so OpenCode loads the skill when it works with Beads. Their instruction files stay as they are; in other projects the agents only know from `~/AGENTS.md` that Beads is there. `bd setup --global` isn't used for this: it writes Beads' whole section into the instruction files. Claude Code and Codex also get their own names in bd, `claude` and `codex`, as `BEADS_ACTOR` in Claude Code's `env` in `~/.claude/settings.json` and in Codex's `[shell_environment_policy.set]` in `~/.codex/config.toml`. Both run as `agent`, so otherwise bd would record their claims under your git `user.name` and couldn't tell them apart: one agent could claim an issue the other is working on as if it were its own. A `BEADS_ACTOR` you set there yourself is kept, and `bd` in your own terminal still uses your name. bd's anonymous usage metrics are turned off; `bd metrics on` turns them back on. `~/AGENTS.md` tells the agents to start Beads in a project with `bd init --skip-agents`, which leaves the project's `AGENTS.md` alone too.

  bd 1.4.0's amd64 release only starts on CPUs with x86-64-v3 (AVX2), unlike 1.3.4. This is a regression from C code its build links in ([#8779](https://github.com/gastownhall/beads/issues/8779)), not a choice by the Beads maintainers. Most current servers have v3, but some virtual machines hide it, such as Proxmox's default CPU type. `ld.so --help | grep x86-64-v3` shows `supported` when the server has it. Without it, `install-agent-tools` reports beads as FAILED rather than leaving a `bd` that doesn't start; run `install-agent-tools --only beads --update` once a fixed release is out.
- [mise](https://mise.jdx.dev) installs language runtimes and CLI tools per user and per project, without sudo: Node, Python, Go and more. Node LTS and [uv](https://docs.astral.sh/uv/) become the defaults, and `~/.bashrc` gets mise's activation line, so a terminal opened afterwards has the versions each project asks for. `~/AGENTS.md` tells the agents to pin a project's versions with `mise use`.
- [agent-browser](https://agent-browser.dev) lets agents open, click through and screenshot pages. It is installed with mise's Node into `~/.local`, as its native binary, so it runs without Node on PATH. It drives the system Google Chrome from the setup script; `agent-browser install` would download a Chrome that can't start its sandbox here.
- [context7](https://context7.com) is a hosted MCP server with current library docs, registered with Claude Code, Codex and OpenCode. It works without an account at low rate limits, which every agent on the server shares. For higher limits, sign up at [context7.com/dashboard](https://context7.com/dashboard?tab=settings), create a free API key, and paste it when `install-agent-tools` asks; Enter skips it. To add or change the key later: `install-agent-tools --only context7 --update`.

  For OpenCode, registration uses `opencode mcp add --global`. Status checks read the global configuration sources from `opencode --standalone debug config`, using jq (installed by the server setup) to inspect its JSON output. A fresh temporary server reads the saved config without relying on the MCP listing, which can be empty during startup. OpenCode handles its JSON/JSONC files and preserves comments; registration does not start an OAuth login. Without a new key, an existing registration is left untouched. If both global `opencode.json` and `opencode.jsonc` exist in `~/.config/opencode` (respecting `XDG_CONFIG_HOME`), consolidate them into one file before changing the registration: the CLI writes JSON first, while JSONC takes precedence when OpenCode loads them. The script refuses that ambiguous write.

Codex runs commands in its `workspace-write` sandbox, which has no network, so no sockets, not even to localhost, and keeps `.git` read-only. So the commands `~/AGENTS.md` tells agents to use fail there: Docker, agent-browser, `ss`, `git worktree`, `git ls-remote`, and also dev servers, tests that open sockets and installs. Codex asks you to run each one outside the sandbox, and an agent started unattended waits until you answer. When Codex is selected, `install-agent-tools` writes rules that let these run without asking to `~/.codex/rules/agent-vps.rules`, and replaces that file on every run. Each rule allows every command that starts with its words, such as `docker` or `git worktree add`, so it ends before the paths, container names, browser sessions and ports that change from run to run. Commands a project needs, such as `mise exec -- pnpm`, go in `~/.codex/rules/default.rules`, where Codex also saves the commands you approve for good; check what it saved there, and cut a rule that ends in a path, ID or port back to the words before it. Codex checks no rule for a command with a `VAR=value` prefix, redirection, `$(...)` or a heredoc, so approve those once, never for good; `~/AGENTS.md` tells Codex to avoid them. `codex execpolicy check --rules ~/.codex/rules/agent-vps.rules -- docker ps` shows what a command gets. Codex reads its rules when a session starts.

On a server set up before `install-agent-tools` existed, add it as `app` from a download of the repository (step 2 of Usage): `sudo install -m 0755 install-agent-tools.sh /usr/local/bin/install-agent-tools`. Or install the tools by hand:

```bash
curl -fsSL https://claude.ai/install.sh | bash
curl -fsSL https://chatgpt.com/codex/install.sh | sh
# OpenCode's installer updates ~/.bashrc; link it into ~/.local/bin for all shells
curl -fsSL https://opencode.ai/v2/install | bash
mkdir -p ~/.local/bin && ln -sfn ~/.opencode/bin/opencode ~/.local/bin/opencode
```

Log in once:

- Claude Code: run `claude`. When no browser opens, copy the login URL it shows, sign in on your laptop and paste the code back. The first time you start `claude` in a folder, it asks whether you trust it; until you do, it runs no hooks there, Beads' included.
- Codex: run `codex login --device-auth` and follow the device code flow. Then start `codex`: it shows **Hooks need review** for the hooks `install-agent-tools` added to `~/.codex/hooks.json` (Beads'). Choose **Review hooks** to look at them, or **Trust all and continue**. Codex runs no hook you haven't trusted, so without this Beads doesn't work in Codex. A hook that changes later, for example with a new bd release, asks again.
- OpenCode: run `opencode`, then `/connect` to pick a model provider and paste its API key. OpenCode includes free models to start with, so a key is only needed to connect a provider of your choice. Logging in stays manual: the script installs OpenCode, but connecting it to a provider is up to you.
- GitHub CLI: log it in as a GitHub account of the agents' own, not yours. [GitHub's terms](https://docs.github.com/en/site-policy/github-terms/github-terms-of-service) allow one free machine account next to your personal one. Add it as a collaborator with write access to only the repositories the agents work on (**Settings > Collaborators** in each; in an organization it becomes an outside collaborator), and accept each invitation while signed in as it. It reaches nothing else, and removing it from a repository ends the agents' access there. Its pushes, pull requests and comments carry its name, so GitHub notifies you of them and it can request your review.

  Signed in as that account, create a [personal access token (classic)](https://github.com/settings/tokens/new) with an expiry date and the scopes `repo` and `read:org`, the minimum `gh` accepts; add `workflow` only if agents change files in `.github/workflows`. A fine-grained token won't do: those can't reach repositories where their account is a collaborator. A classic token reaches every repository its account can, which for this account means only the ones you added it to. An organization can block classic tokens (**Settings > Personal access tokens** of the organization); allow them there if its repositories are out of reach. Then, as `agent`:

  ```bash
  gh auth login --with-token     # paste the token, press Enter, then Ctrl-D
  gh auth setup-git              # git push and pull over HTTPS use gh's login
  git config --global url."https://github.com/".insteadOf git@github.com:   # SSH URLs use HTTPS too
  git config --global user.name "<the account's name>"
  git config --global user.email "<its no-reply address from github.com/settings/emails, signed in as it>"
  gh auth status
  ```

  Clone with `gh repo clone <owner>/<repo>`, which uses HTTPS. `agent` has no SSH keys, so `git clone git@github.com:...`, the SSH URL GitHub's Clone button offers, would fail with `Permission denied (publickey)`; the `insteadOf` line switches such URLs to HTTPS, submodules' included. gh keeps the token in plain text in `~/.config/gh/hosts.yml`, where every agent can read it, which is why its account should reach only the repositories you picked. Before it expires, create a new one and run `gh auth login --with-token` again. If `gh` is already logged in as you, run `gh auth logout` before logging in as the new account, then delete your old token on GitHub. `~/AGENTS.md` lets agents read, commit and push, and tells them to ask before anything else that writes to GitHub, such as pull requests, issues and comments.

  Without a second account, a [fine-grained token](https://github.com/settings/personal-access-tokens/new) of your own, with **Repository access: Only select repositories** and **Contents: Read and write**, is enough for committing and pushing. Whatever agents do on GitHub is then done as you, though: GitHub doesn't notify you of your own pull requests or let you review them.

Their tokens stay in `agent`'s home. Run agents directly in herdr terminals, not inside tmux, so herdr can see their status.

### Credentials

Every agent can read everything in `agent`'s home, so give the account only what you would hand to an agent:

- Use narrow, short-lived credentials: for example an expiring token of a GitHub account that is a collaborator only on the repositories the agents work on, or a deploy key per repository.
- Never copy `app`'s SSH keys, your personal keys, or cloud administrator credentials into `agent`'s home.
- Keep a list of what you gave it, the context7 API key included. To revoke: delete the tokens where they were issued (GitHub settings, cloud console, the context7 dashboard), remove the agents' GitHub account from your repositories, log the agents out (`/logout` in Claude Code, `codex logout`, `opencode auth logout`), and remove the server from the tailnet in the Tailscale admin console if needed.

## Previews of web apps

Agents run dev servers on ports 3000-3999, listening on all interfaces (for example `--host 0.0.0.0 --port 3000`). Open them from your laptop or phone at `http://<server-name>:3000`.

- Common defaults fall outside the range, such as Vite's 5173 and 8080. `agent`'s `~/AGENTS.md` tells the agents to pick a port from 3000-3999; if you widen the range in the tailnet policy, change it there too.
- Rootless containers publish the same way: `ports: ["3001:80"]` in Compose makes the container reachable at `http://<server-name>:3001`. Their ports are host sockets, so UFW keeps them off the public internet.
- For HTTPS, which some browser features require, `app` can serve a port on the tailnet: `sudo tailscale serve --bg 3000` makes it available at `https://<server-name>.<your-tailnet>.ts.net`; `sudo tailscale serve reset` stops it. This needs HTTPS certificates enabled in the tailnet, and the first certificate publishes the server's name in Certificate Transparency logs. Your devices reach it through the policy's `tcp:443` grant; without that grant the URL times out. The grant gives agents nothing more: `agent` and rootless containers can't listen on ports below 1024, so only `tailscale serve` uses 443. Agents can't run `tailscale serve`: control over Tailscale could also make services public.

## What the sandbox protects, and what it doesn't

Protected:

- The server: `agent` can't become root, use the rootful Docker daemon, or change system files, the firewall or Tailscale.
- `app`: its keys, files and sudo stay out of `agent`'s reach.
- The server's resources: memory, CPU and processes are capped for everything `agent` runs, rootless containers included.
- Exposure: nothing `agent` runs is reachable from the internet, and the server can't connect to your other tailnet devices.

Not protected:

- Everything in `agent`'s home: every agent can read and change all of the code, tokens and agent logins there.
- Codex's own sandbox, for the commands its rules allow: Docker can mount any folder `agent` can read, so those commands have all of `agent`'s access.
- Outbound traffic: agents have full internet access, so they can send anything they can read anywhere, and can push or deploy with any token you give them.
- Your judgement: an agent that follows malicious instructions in a web page, issue or dependency acts with all of `agent`'s access.
- Your devices: anyone who can use your signed-in laptop or phone can reach `agent`.
- Kernel bugs: rootless containers rely on user namespaces, which add kernel attack surface.

## After herdr works: close public SSH

Public SSH stays open as a fallback until you know access over the tailnet works. Closing it leaves nothing on the server's public address for scanners or for a flaw in `sshd` to reach; in return, when Tailscale fails, your provider's console is the only way in. So close it only after the console login from step 6 of Usage works. Once `ssh -p 20202 app@<server-name>` works from your laptop, keep that session open and, as `app`:

```bash
sudo ufw allow in on tailscale0 to any port 20202 proto tcp comment 'SSH over the tailnet'
sudo ufw delete allow 20202/tcp
```

Tailscale's own firewall rules already accept tailnet traffic before UFW sees it; the first rule documents the intent and keeps working if that changes. From another terminal, check `ssh -p 20202 app@<server-name>` again before closing the session. You can then also close the SSH port in your provider's firewall. From the internet only Tailscale's UDP port remains reachable, which Tailscale opens itself and which answers only to tailnet peers.

To undo it, log in as root on the provider's console and run `ufw allow 20202/tcp`.

## Recovery

- **`install-agent-tools` fails with curl error 23 when writing to `/tmp`:** if downloads into your home directory work, use a temporary directory there, as `agent`:

  ```bash
  mkdir -p "$HOME/.cache/install-agent-tools"
  TMPDIR="$HOME/.cache/install-agent-tools" install-agent-tools --only mise --update
  ```

  Change `--only mise` to the tools you need. Newer copies of the script use the user's cache by default; update `/usr/local/bin/install-agent-tools` as described under Changing things later.
- **Lost access over the tailnet:** log in as `app` over public SSH if it is still open, or as root on your provider's console (step 6 of Usage), then check `tailscale status`. If the server's node key was revoked, rejoin with a new tagged key: `sudo tailscale up --auth-key=file:/path/to/key --ssh`.
- **A misbehaving agent:** as `app`, stop everything `agent` runs, herdr and rootless containers included, and keep it from starting at boot:

  ```bash
  sudo loginctl disable-linger agent
  sudo loginctl terminate-user agent
  ```

  Then revoke the tokens it held (see Credentials). `sudo loginctl enable-linger agent` lets it run again.
- **agent-browser fails with `No usable sandbox!`:** it is using a Chrome other than the system one, usually one an agent downloaded with `agent-browser install`. Point it at the system Chrome, for example in `agent`'s `~/.bashrc`: `export AGENT_BROWSER_EXECUTABLE_PATH=/usr/bin/google-chrome-stable`. If Chrome is missing, install it as shown under Changing things later.
- **Different resource limits:** edit `/etc/systemd/system/user-$(id -u agent).slice.d/50-agent-limits.conf`, then `sudo systemctl daemon-reload`.
- **The rootful Docker daemon:** `sudo systemctl enable --now containerd.service docker.socket docker.service`. `app` is in the docker group, so that daemon gives `app` root, as upstream; `agent` stays outside it.
- **A failed run:** the script runs once; start again on a fresh server.

## Things to know

### Fresh servers only, one run

The script refuses to run when the `app` or `agent` user already exists or when `harden.sh` has already run. If a run fails halfway, for example because the auth key was already used, start again on a fresh server.

### `app` is a full administrator

Passwordless sudo gives `app` full control of the host. Protect its SSH keys accordingly, and don't run agents or untrusted workloads as `app`.

### Cloud firewalls

Many providers filter traffic before it reaches the server. Allow the SSH port there too, or you won't be able to connect over the internet.

### Updates after the first run

The package upgrade runs once. Ubuntu's unattended-upgrades keeps installing Ubuntu security updates by default, and the script leaves that policy unchanged. Packages from Docker's, Tailscale's, Google's and GitHub's repositories aren't part of the default policy; update them as `app` with `sudo apt update && sudo apt upgrade`. Keep Chrome current: agents open pages you don't control with it. The agents and `hc` live in `agent`'s home and update themselves or with their own update commands (`hc update`); `install-agent-tools --update` updates everything it installed.

### Changing things later

The script doesn't manage the server after its run. Files it writes, besides those from `harden.sh`:

- `/etc/systemd/system/user-<uid>.slice.d/50-agent-limits.conf`: `agent`'s resource limits.
- `/etc/systemd/system/user@<uid>.service.d/50-agent-delegate.conf`: cgroup controllers for rootless Docker.
- `/etc/apt/sources.list.d/tailscale.list` and `/usr/share/keyrings/tailscale-archive-keyring.gpg`: Tailscale's package repository.
- `/etc/apt/sources.list.d/google-chrome.sources` and `/usr/share/keyrings/google-chrome.gpg`: Google's Chrome repository. The script writes the first to install Chrome, and Chrome's package replaces it with its own and adds the key.
- `/etc/apt/sources.list.d/github-cli.list` and `/etc/apt/keyrings/githubcli-archive-keyring.gpg`: the GitHub CLI's package repository, at the paths GitHub's install guide uses.
- `/etc/hostname` and the `127.0.1.1` line in `/etc/hosts`: the server's name.
- `/etc/cloud/cloud.cfg.d/99-agent-vps-hostname.cfg`: keeps cloud-init from restoring the provider's name.
- `/usr/local/bin/install-agent-tools`: a copy of `install-agent-tools.sh`. Replace it with a newer revision's copy as `app`: `sudo install -m 0755 install-agent-tools.sh /usr/local/bin/install-agent-tools`.
- `/home/agent/AGENTS.md`, `/home/agent/.codex/AGENTS.md` and `/home/agent/.config/opencode/AGENTS.md` (links to it) and `/home/agent/.claude/CLAUDE.md`: the agents' notes, from `agent-home/`. They belong to `agent`; add your own notes to `~/AGENTS.md`.

On a server set up before `agent-home/` existed, add the notes as `app` from a download of the repository (step 2 of Usage):

```bash
sudo -u agent tee /home/agent/AGENTS.md >/dev/null <agent-home/AGENTS.md
sudo -u agent mkdir -p /home/agent/.codex /home/agent/.config/opencode /home/agent/.claude
sudo -u agent ln -s ../AGENTS.md /home/agent/.codex/AGENTS.md
sudo -u agent ln -s ../../AGENTS.md /home/agent/.config/opencode/AGENTS.md
echo '@~/AGENTS.md' | sudo -u agent tee -a /home/agent/.claude/CLAUDE.md >/dev/null
```

If `/home/agent/.codex/AGENTS.md` or `/home/agent/.config/opencode/AGENTS.md` already exists, the link fails: move its lines to the end of `/home/agent/AGENTS.md`, delete it and run the `ln` line again.

On a server set up before the script installed Chrome, install it as `app`. Its package adds Google's repository, so `apt upgrade` keeps it current:

```bash
curl -fsSLo /tmp/google-chrome.deb "https://dl.google.com/linux/direct/google-chrome-stable_current_$(dpkg --print-architecture).deb"
sudo apt install /tmp/google-chrome.deb && rm /tmp/google-chrome.deb
```

On a server set up before the script installed the GitHub CLI, install it as `app` the way the script does. If the `sha256sum` check fails, GitHub has replaced its key: compare it with the hash in [GitHub's install guide](https://github.com/cli/cli/blob/trunk/docs/install_linux.md) before going on.

```bash
curl -fsSLo /tmp/githubcli.gpg https://cli.github.com/packages/githubcli-archive-keyring.gpg \
  && echo "6084d5d7bd8e288441e0e94fc6275570895da18e6751f70f057485dc2d1a811b  /tmp/githubcli.gpg" | sha256sum -c \
  && sudo install -D -m 0644 /tmp/githubcli.gpg /etc/apt/keyrings/githubcli-archive-keyring.gpg \
  && echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
    | sudo tee /etc/apt/sources.list.d/github-cli.list >/dev/null \
  && sudo apt update && sudo apt install gh
rm -f /tmp/githubcli.gpg
```

To rename the server later, as `app`: `sudo hostnamectl set-hostname <name>`, update the `127.0.1.1` line in `/etc/hosts` and the names in the cloud-init file, then `sudo tailscale set --hostname=<name>`, and update the machine in herdr.

To change the SSH port, edit `/etc/ssh/sshd_config.d/00-secure-ubuntu-server.conf`, the UFW rules, `/etc/fail2ban/jail.d/secure-ubuntu-server.local` and the port in the tailnet policy. Copies of files the scripts replaced are kept under `/var/backups/secure-ubuntu-server/`.

### Memory overcommit

`harden.sh` sets `vm.overcommit_memory = 1` in `/etc/sysctl.d/90-secure-ubuntu-server.conf`. It's workload tuning for services like Redis, not a security setting.

## Development

```bash
bash tests/run-tests.sh        # harden.sh, unchanged from upstream
bash tests/run-agent-tests.sh  # setup-agent-server.sh and install-agent-tools.sh
```

Both run shellcheck (if installed), syntax checks and regression tests as a regular user, without network access. Validate changes in a disposable Ubuntu 26.04 VM before a release.

`harden.sh` and `tests/run-tests.sh` are never edited in this fork, so upstream fixes merge cleanly: use GitHub's Sync fork, or `git fetch upstream && git merge upstream/main`. `setup-agent-server.sh` loads `harden.sh`'s helper functions, and its tests fail if an upstream change renames one or clashes with a function name. `CHANGELOG.md` is upstream's history of `harden.sh`; the fork's own changes are in [`CHANGELOG-agent.md`](CHANGELOG-agent.md).

## Credits

_This repository is a fork of [kkomelin/secure-ubuntu-server](https://github.com/kkomelin/secure-ubuntu-server), which was forked from [shiroyasha/secure-server](https://github.com/shiroyasha/secure-server) and is now maintained separately._
