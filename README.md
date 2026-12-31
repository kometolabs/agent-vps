# Agent VPS

> Turn a fresh Ubuntu VPS into a hardened home for Claude Code, Codex, OpenCode, and Pi, managed with [herdr](https://herdr.dev) over [Tailscale](https://tailscale.com).

**Requires a fresh Ubuntu 26.04 LTS server. Run once, before installing other software.** Other Ubuntu releases, including 24.04, are refused.

Validated on a fresh Ubuntu 26.04 VM and a real VPS with Tailscale and herdr. Test on a disposable server first. See [validation coverage](docs/operations.md#validation-coverage) for details.

[Setup](#before-you-start) · [Agent tools](#set-up-herdr-and-the-agents) · [Previews](#previews-of-web-apps) · [Security](#security-model-and-limits) · [Recovery](docs/operations.md#recovery)

## How it works

herdr runs agents with the permissions of the account it connects as. This setup separates administration from agent work:

| Account | Purpose | Permissions | Access |
| --- | --- | --- | --- |
| `app` | Server maintenance | Full administrator, passwordless sudo | `sshd` on your SSH port, using your GitHub SSH keys |
| `agent` | herdr, coding agents, dev servers | Unprivileged account with resource limits | Tailscale SSH on the tailnet, no key needed |

The setup:

- Runs upstream's [`harden.sh`](harden.sh): package upgrades, SSH key login, UFW, Fail2ban, and shared memory hardening.
- Joins Tailscale with a tagged auth key and enables Tailscale SSH. Application ports stay private; admin SSH remains public initially.
- Creates `agent` with memory, CPU, and process limits, and checks its access restrictions.
- Sets up [rootless Docker](https://docs.docker.com/engine/security/rootless/) for databases and browsers; disables the rootful Docker daemon and containerd.
- Installs Chrome's headless shell for agent-browser, with a daily timer that keeps it current, and GitHub CLI, and copies the tools installer and shared agent instructions into place. Browser and GitHub CLI failures produce warnings; see [installation details](docs/operations.md#setup-details) and [manual installation](docs/operations.md#changing-things-later).

All agents share `agent`'s files and credentials. Read [Security model and limits](#security-model-and-limits) before giving them access to repositories or services.

## Before you start

You need:

- A fresh **Ubuntu 26.04 LTS** server with root SSH access. The script refuses an existing `app` or `agent` account or a previous `harden.sh` run. After a partial failure, start again on a fresh server.
- A GitHub account with at least one [SSH key](https://github.com/settings/keys); its keys are installed for `app`.
- Tailscale on your laptop and phone, configured below.
- Your chosen SSH port allowed in your provider's firewall, if it has one. The default is `20202`.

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
       // Tailscale SSH lands only in the unprivileged agent account, never in app or root.
       { "action": "accept", "src": ["autogroup:member"], "dst": ["tag:agent-server"], "users": ["agent"] }
     ]
   }
   ```

   This replaces the default policy, which allows every device to reach every other one on every port. If you share the tailnet with other people or already have a policy, merge these rules into it instead, and make sure no other rule gives broader access to `tag:agent-server`: rules add up, so a broader one would still apply.
3. Optional, for HTTPS previews: in **DNS**, keep MagicDNS on and enable **HTTPS Certificates**. Certificates are recorded in public Certificate Transparency logs, so the first one for the server publishes `<server-name>.<your-tailnet>.ts.net`: the name, not access to the server. Pick `TS_HOSTNAME` with that in mind.
4. In **Settings > Keys**, generate an auth key: not reusable, with the tag `tag:agent-server`. Keep it at hand; it is needed once.

## Usage

### 1. SSH into your fresh server as root

```bash
ssh root@your-server-ip
```

### 2. Download a revision you have reviewed

Download the whole repository at one revision: the setup needs `harden.sh` beside it.

```bash
REV=agent-v1.4.0  # better: a commit SHA you have reviewed
curl -fsSL -o agent-vps.tar.gz "https://github.com/kometolabs/agent-vps/archive/${REV}.tar.gz"
mkdir agent-vps && tar -xzf agent-vps.tar.gz -C agent-vps --strip-components=1
cd agent-vps
less setup-agent-server.sh harden.sh update-chrome-headless-shell.sh
```

### 3. Optionally set environment variables

```bash
export GITHUB_USERNAME=your_username
export SSH_PORT=20202
```

The script prompts for missing values and asks for the Tailscale auth key without displaying it. Keep that key off the command line and out of shell history. `SSH_PORT` cannot be 22 (used by Tailscale SSH), 80, or 443.

| Optional variable | Default | Meaning |
| --- | --- | --- |
| `TS_HOSTNAME` | `agent-vps` | Hostname and MagicDNS name; lowercase letters, digits, and hyphens |
| `AGENT_MEMORY_MAX` | `85%` | Memory limit: percentage, bytes such as `6G`, or `infinity` |
| `AGENT_CPU_QUOTA` | 90% of all cores | CPU time as a percentage of one core; `200%` is two cores |
| `AGENT_TASKS_MAX` | `8192` | Process and thread limit, or `infinity` |

For multiple servers, choose a unique `TS_HOSTNAME` and a separate one-time auth key for each. Otherwise, Tailscale adds suffixes to duplicate names. The policy covers every server tagged `tag:agent-server` and prevents connections between them.

### 4. Run the setup script

```bash
bash setup-agent-server.sh
```

The final summary includes the server's MagicDNS name, used as `<server-name>` below. The script leaves rebooting to you.

### 5. Check your logins before closing the root session

**Keep the root session open.** From your laptop, with Tailscale connected, check all three logins and accept their host keys:

```bash
ssh -p 20202 app@your-server-ip          # admin, over the internet
ssh -p 20202 app@<server-name>           # admin, over the tailnet
ssh agent@<server-name>                  # agent, through Tailscale SSH
```

Replace `20202` with your configured SSH port throughout these examples.

As `app`, `sudo -n true && echo "sudo works"` should succeed. As `agent`, `sudo -n true` should fail. For connection failures, check the tailnet policy and provider firewall. If you lose the root session, use the provider's console, rescue system, or root password reset.

### 6. Set a password for your provider's console

The provider's console requires a password; SSH keys do not work there. In the root session:

```bash
passwd
```

Store a strong, unique password in your password manager, then test it on the provider's console. SSH still refuses root login and passwords. Protect your provider account with two-factor authentication: console access gives control of the server.

### 7. Reboot when convenient

```bash
sudo reboot
```

`agent`'s rootless Docker starts automatically after reboot.

## Set up herdr and the agents

### Add the server to herdr

From your laptop, with herdr installed:

```bash
hc machine add agent@<server-name> --name agents
```

herdr asks before copying `hc` (herdr-core) to the server. You can also install it as `agent` with `install-agent-tools --only herdr`. The desktop add-machine dialog and phone app use the same target, `agent@<server-name>`; keep Tailscale connected on the phone.

herdr runs as `agent`'s systemd user service, within its resource limits. It keeps agents working after you disconnect. After a reboot, the next connection starts it again; agents that support session resumption can resume.

### Install the tools as `agent`

In a herdr terminal on the server:

```bash
install-agent-tools                             # install all tools below
install-agent-tools --only claude,codex,opencode,pi  # select tools
install-agent-tools --list                       # show installed tools
install-agent-tools --update                     # rerun installers to update
```

Tools come from vendor installers or packages and live in `agent`'s home. Existing tools are skipped unless updating. The installer refuses root and accounts with administrator or Docker-group access.

| Tool | Purpose |
| --- | --- |
| Claude Code, Codex, OpenCode, [Pi](https://pi.dev) | Coding agents |
| [Beads](https://github.com/gastownhall/beads) | Issue tracking, with agent skills and Claude Code/Codex hooks |
| herdr-core (`hc`) | Connect the server to herdr's apps |
| [mise](https://mise.jdx.dev) | Per-project runtimes; Node LTS and [uv](https://docs.astral.sh/uv/) are installed as defaults |
| [agent-browser](https://agent-browser.dev) | Browser automation using Chrome's headless shell |
| [Context7](https://context7.com) | Current library docs via MCP, registered with all four agents |
| [depguard](https://depguard.dev) | npm package audits via MCP, registered with all four agents |

Context7 works without an account at shared, low rate limits. For higher limits, create a [free API key](https://context7.com/dashboard?tab=settings) and paste it when prompted; Enter skips it. Add or change it later with `install-agent-tools --only context7 --update`.

depguard checks npm packages for malware and supply-chain risks before installation, and needs no account or key. Its MCP server is pinned to a version and runs with `npx` through mise's full path, using mise's Node LTS, so it starts however the agent was launched; `install-agent-tools --update` refreshes it. `~/AGENTS.md` tells agents to check each package with `depguard_guard` before installing it, and projects with a lock file with `depguard_audit_project`.

See the [tool reference](docs/agent-tools.md) for integration details, Beads CPU compatibility, and Codex command approvals.

### Log in once

- **Claude Code:** run `claude`. If no browser opens, follow its login URL on your laptop and paste the code back. Trust the project folder when prompted so its Beads hooks can run.
- **Codex:** run `codex login --device-auth`, then `codex`. At **Hooks need review**, review and trust the installed Beads hooks. Hooks that change require approval again.
- **OpenCode:** run `opencode`, then `/connect` to select a provider and supply its API key. Free models are available without connecting your own provider.
- **Pi:** run `pi`, then `/login` to select a provider and sign in or supply its API key. Use `/model` to choose a model.

For GitHub, use an account dedicated to the agents with access only to their repositories. Follow the [GitHub access guide](docs/agent-tools.md#github-access) to configure its token, HTTPS authentication, and commit identity.

Run agents directly in herdr terminals so herdr can see their status; avoid wrapping them in tmux.

### Credentials

Every agent can read all code, tokens, and logins in `agent`'s home. Use narrow, expiring credentials and keep a list of what you provide, including the Context7 key. Keep `app`'s SSH keys, personal keys, and cloud administrator credentials out of this account.

To revoke access, delete tokens at their issuer, remove the agents' GitHub account from repositories, and log out of the tools (`/logout` in Claude Code and Pi, `codex logout`, `opencode auth logout`). Remove the server from the Tailscale admin console if needed.

## Previews of web apps

Run dev servers on **ports 3000–3999**, listening on all interfaces, for example `--host 0.0.0.0 --port 3000`. Open `http://<server-name>:3000` from your laptop or phone.

Defaults such as Vite's 5173 and port 8080 fall outside the allowed range. If you widen it, update both the tailnet policy and `agent`'s `~/AGENTS.md`. Rootless containers use the same range: `ports: ["3001:80"]` in Compose exposes `http://<server-name>:3001`; UFW blocks public access to those host sockets.

For features that require HTTPS, run this as **`app`**:

```bash
sudo tailscale serve --bg 3000
```

Open `https://<server-name>.<your-tailnet>.ts.net`. This requires tailnet HTTPS certificates and the policy's `tcp:443` grant. Issuing a certificate publishes the server's name in Certificate Transparency logs. Stop serving with `sudo tailscale serve reset`.

`agent` and its rootless containers cannot bind ports below 1024 or manage Tailscale. HTTPS serving remains an administrator action because Tailscale controls can also expose services publicly.

## Security model and limits

`agent` has no sudo, access to the rootful Docker socket, or permission to change system files, the firewall, or Tailscale. Its private home is separate from `app`'s. Memory, CPU, and process limits cover all its workloads, including rootless containers.

With the supplied tailnet policy, your devices can reach admin SSH, Tailscale SSH, previews, and HTTPS on the server; the server cannot initiate connections to your other tailnet devices. UFW blocks public application ports. Public admin SSH can be [closed after setup](#after-herdr-works-close-public-ssh).

These controls have limits:

- **Agents share access.** Every agent can read or change the others' code and credentials. Agents have full outbound internet access and can send data, push code, or deploy using tokens you provide.
- **Instructions can be malicious.** Content from pages, issues, or dependencies can influence agents, which act with all of `agent`'s permissions.
- **Codex approvals expand its access.** Allowed Docker commands can mount any folder readable by `agent`; see [command approvals](docs/agent-tools.md#codex-command-approvals).
- **Host and device security still matter.** Rootless containers share the kernel, and user namespaces add attack surface. Anyone using your signed-in laptop or phone can reach `agent`.

`app` has full administrator access through passwordless sudo. Protect its SSH keys and keep agents and untrusted workloads in `agent`.

## After herdr works: close public SSH

First test [console recovery](#6-set-a-password-for-your-providers-console) and `ssh -p 20202 app@<server-name>`. Once public SSH is closed, a Tailscale outage requires the provider's console.

Keep your tailnet SSH session open and run as `app`:

```bash
sudo ufw allow in on tailscale0 to any port 20202 proto tcp comment 'SSH over the tailnet'
sudo ufw delete allow 20202/tcp
```

Use your chosen SSH port in both commands. Tailscale's rules already accept tailnet traffic before UFW; the explicit rule records the intent. Check the tailnet login again from another terminal before closing your session. You can then close the SSH port in the provider's firewall too. Tailscale's UDP port remains available to tailnet peers.

To reopen public SSH, log in as root on the provider's console and run `ufw allow 20202/tcp` (or your chosen port).

## Updates and recovery

See [rolling out updates](docs/updates.md) for the full release runbook and who does what. In short:

As `app`, update system packages with `sudo apt update && sudo apt upgrade`. Ubuntu security updates follow the existing unattended-upgrades policy; third-party repositories require these manual updates. Chrome's headless shell, which opens the untrusted pages agents visit, updates itself daily; `sudo update-chrome-headless-shell` updates it now.

As `agent`, run `install-agent-tools --update` for its tools; agents also update themselves, and herdr-core has `hc update`. Setup runs once and does not manage subsequent server changes.

For emergency access, use public SSH as `app` while it remains open, or the provider's console as root. To stop all agent workloads and prevent automatic startup, run as `app`:

```bash
sudo loginctl disable-linger agent
sudo loginctl terminate-user agent
```

Revoke its tokens if needed. `sudo loginctl enable-linger agent` allows startup again. See [operations and recovery](docs/operations.md) for troubleshooting, configuration files, and older-server instructions.

## Development

```bash
bash tests/run-tests.sh        # harden.sh, unchanged from upstream
bash tests/run-agent-tests.sh  # setup-agent-server.sh and install-agent-tools.sh
```

Both run shellcheck (if installed), syntax checks, and regression tests as a regular user without network access. Validate changes on a disposable Ubuntu 26.04 VM before a release; see [RELEASE.md](RELEASE.md).

`harden.sh` and `tests/run-tests.sh` stay unchanged from upstream so fixes merge cleanly. The agent setup lives in `setup-agent-server.sh`, which loads upstream's helper functions; its tests detect renamed or conflicting functions. Fork changes are recorded in [CHANGELOG-agent.md](CHANGELOG-agent.md); [CHANGELOG.md](CHANGELOG.md) remains upstream's history.

## Credits

A fork of [kkomelin/secure-ubuntu-server](https://github.com/kkomelin/secure-ubuntu-server), itself forked from [shiroyasha/secure-server](https://github.com/shiroyasha/secure-server). This fork is maintained separately.
