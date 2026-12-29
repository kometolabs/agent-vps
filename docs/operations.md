# Operations and recovery

See the [README](../README.md) for first-time setup, previews, security limits, and updates, and [rolling out updates](updates.md) for the release runbook. Commands that change the host run as `app` unless stated otherwise.

## Validation coverage

The setup has been validated in these environments:

- **Fresh Ubuntu 26.04 VM with [Headscale](https://github.com/juanfont/headscale):** installation, account boundaries, resource limits, rootless Docker, network exposure, reboots, global agent instructions including OpenCode's link, Google Chrome with agent-browser, mise, Beads hooks and OpenCode's Beads skill, Codex rules, and Context7 registration with Claude Code, Codex, and OpenCode.
- **Disposable Ubuntu 26.04 cloud VM:** both test suites, mise's Node LTS and uv, Pi 1.12.0 through its managed installer, the `~/.local/bin/pi` link, startup through `mise exec`, and anonymous Context7 registration in Pi's global MCP configuration.
- **Disposable Ubuntu 26.04.1 KVM VM:** both test suites, every tool `install-agent-tools` installs, the update from agent-v1.3.0's depguard registration with `--only depguard --update`, depguard's MCP server starting without mise's activation on PATH and without trusting a project's mise config, and Claude Code connecting to depguard and Context7 that way.
- **Real server with Tailscale's free Personal plan and herdr's desktop and phone apps:** tailnet policy, Tailscale SSH, HTTP and HTTPS previews, `install-agent-tools`, Claude Code and Codex in herdr, Beads hooked into both, and the depguard update from agent-v1.3.0, with Claude Code, Pi and OpenCode connected to it and Codex registered.

Test changes on a disposable Ubuntu 26.04 VM before a release; see [RELEASE.md](../RELEASE.md).

## Setup details

- **Hostname:** the setup chooses `agent-vps` or `TS_HOSTNAME` before Tailscale starts, and configures cloud-init to preserve it. Provider defaults can reveal the plan, RAM, or data center. HTTPS certificates publish the server's name in Certificate Transparency logs.
- **Tailscale tag:** a server that joins without a tag is logged out and setup stops. An untagged server could match Tailscale's default SSH rule, which allows its owner to log in as any user, including root.
- **Resource limits:** the setup checks the kernel's cgroup files to verify the configured memory, CPU, and process limits. It delegates cgroup controllers for rootless Docker and disables the rootful Docker daemon and containerd.
- **Chrome:** Google's package installs Chrome at the path covered by Ubuntu's AppArmor profiles, allowing its sandbox to create user namespaces. Chrome downloaded by agent-browser lacks that profile. The setup checks headless startup as `agent`; unsupported architectures (other than amd64 and arm64) and installation failures produce a warning.
- **GitHub CLI:** the setup checks the repository signing key against GitHub's published SHA-256 before installing `gh`. A key mismatch or installation failure produces a warning.
- **Account checks:** before copying the installer and agent instructions, the setup verifies that `agent` cannot use sudo, write the rootful Docker socket, enter `app`'s home or backups, read sudoers, or change Tailscale settings.

## User services over SSH

herdr terminals have the full user session environment. A plain `ssh agent@<server-name>` shell lacks `XDG_RUNTIME_DIR`, so `systemctl --user` fails until you run this as `agent`:

```bash
export XDG_RUNTIME_DIR=/run/user/$(id -u)
```

Docker works in both environments.

## Recovery

- **`install-agent-tools` fails with curl error 23 when writing to `/tmp`:** if downloads into your home directory work, use a temporary directory there, as `agent`:

  ```bash
  mkdir -p "$HOME/.cache/install-agent-tools"
  TMPDIR="$HOME/.cache/install-agent-tools" install-agent-tools --only mise --update
  ```

  Change `--only mise` to the tools you need. Newer copies of the script use the user's cache by default; update `/usr/local/bin/install-agent-tools` as described under [Changing things later](#changing-things-later).
- **Lost access over the tailnet:** log in as `app` over public SSH if it is still open, or as root on your provider's console ([console setup](../README.md#6-set-a-password-for-your-providers-console)), then check `tailscale status`. If the server's node key was revoked, rejoin with a new tagged key: `sudo tailscale up --auth-key=file:/path/to/key --ssh`.
- **A misbehaving agent:** as `app`, stop everything `agent` runs, herdr and rootless containers included, and keep it from starting at boot:

  ```bash
  sudo loginctl disable-linger agent
  sudo loginctl terminate-user agent
  ```

  Then revoke the tokens it held (see [Credentials](../README.md#credentials)). `sudo loginctl enable-linger agent` lets it run again.
- **agent-browser fails with `No usable sandbox!`:** it is using a Chrome other than the system one, usually one an agent downloaded with `agent-browser install`. Point it at the system Chrome, for example in `agent`'s `~/.bashrc`: `export AGENT_BROWSER_EXECUTABLE_PATH=/usr/bin/google-chrome-stable`. If Chrome is missing, install it as shown under [Install Chrome on older servers](#install-chrome-on-older-servers).
- **Different resource limits:** edit `/etc/systemd/system/user-$(id -u agent).slice.d/50-agent-limits.conf`, then `sudo systemctl daemon-reload`.
- **The rootful Docker daemon:** `sudo systemctl enable --now containerd.service docker.socket docker.service`. `app` is in the docker group, so that daemon gives `app` root, as upstream; `agent` stays outside it.
- **A failed run:** the script runs once; start again on a fresh server.

## Changing things later

The script doesn't manage the server after its run. From a [reviewed download](../README.md#2-download-a-revision-you-have-reviewed), add the tools installer to an older server as `app`: `sudo install -m 0755 install-agent-tools.sh /usr/local/bin/install-agent-tools`.

Files the setup writes, besides those from `harden.sh`:

- `/etc/systemd/system/user-<uid>.slice.d/50-agent-limits.conf`: `agent`'s resource limits.
- `/etc/systemd/system/user@<uid>.service.d/50-agent-delegate.conf`: cgroup controllers for rootless Docker.
- `/etc/apt/sources.list.d/tailscale.list` and `/usr/share/keyrings/tailscale-archive-keyring.gpg`: Tailscale's package repository.
- `/etc/apt/sources.list.d/google-chrome.sources` and `/usr/share/keyrings/google-chrome.gpg`: Google's Chrome repository. The script writes the first to install Chrome, and Chrome's package replaces it with its own and adds the key.
- `/etc/apt/sources.list.d/github-cli.list` and `/etc/apt/keyrings/githubcli-archive-keyring.gpg`: the GitHub CLI's package repository, at the paths GitHub's install guide uses.
- `/etc/hostname` and the `127.0.1.1` line in `/etc/hosts`: the server's name.
- `/etc/cloud/cloud.cfg.d/99-agent-vps-hostname.cfg`: keeps cloud-init from restoring the provider's name.
- `/usr/local/bin/install-agent-tools`: a copy of `install-agent-tools.sh`. Replace it with a newer revision's copy as `app`: `sudo install -m 0755 install-agent-tools.sh /usr/local/bin/install-agent-tools`.
- `/home/agent/AGENTS.md`, `/home/agent/.codex/AGENTS.md`, `/home/agent/.config/opencode/AGENTS.md` and `/home/agent/.pi/agent/AGENTS.md` (links to it) and `/home/agent/.claude/CLAUDE.md`: the agents' notes, from `agent-home/`. They belong to `agent`; add your own notes to `~/AGENTS.md`.

### Add agent instructions to older servers

On a server set up before `agent-home/` existed, add the notes as `app` from a download of the repository ([download instructions](../README.md#2-download-a-revision-you-have-reviewed)):

```bash
sudo -u agent tee /home/agent/AGENTS.md >/dev/null <agent-home/AGENTS.md
sudo -u agent mkdir -p /home/agent/.codex /home/agent/.config/opencode /home/agent/.claude /home/agent/.pi/agent
sudo -u agent ln -s ../AGENTS.md /home/agent/.codex/AGENTS.md
sudo -u agent ln -s ../../AGENTS.md /home/agent/.config/opencode/AGENTS.md
sudo -u agent ln -s ../../AGENTS.md /home/agent/.pi/agent/AGENTS.md
echo '@~/AGENTS.md' | sudo -u agent tee -a /home/agent/.claude/CLAUDE.md >/dev/null
```

If `/home/agent/.codex/AGENTS.md`, `/home/agent/.config/opencode/AGENTS.md` or `/home/agent/.pi/agent/AGENTS.md` already exists, the link fails: move its lines to the end of `/home/agent/AGENTS.md`, delete it and run the `ln` line again.

### Install Chrome on older servers

On a server set up before the script installed Chrome, install it as `app`. Its package adds Google's repository, so `apt upgrade` keeps it current:

```bash
curl -fsSLo /tmp/google-chrome.deb "https://dl.google.com/linux/direct/google-chrome-stable_current_$(dpkg --print-architecture).deb"
sudo apt install /tmp/google-chrome.deb && rm /tmp/google-chrome.deb
```

### Install GitHub CLI on older servers

On a server set up before the script installed the GitHub CLI, install it as `app` the way the script does. If the `sha256sum` check fails, stop and compare the downloaded key with the hash in [GitHub's install guide](https://github.com/cli/cli/blob/trunk/docs/install_linux.md) before continuing.

```bash
curl -fsSLo /tmp/githubcli.gpg https://cli.github.com/packages/githubcli-archive-keyring.gpg \
  && echo "6084d5d7bd8e288441e0e94fc6275570895da18e6751f70f057485dc2d1a811b  /tmp/githubcli.gpg" | sha256sum -c \
  && sudo install -D -m 0644 /tmp/githubcli.gpg /etc/apt/keyrings/githubcli-archive-keyring.gpg \
  && echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
    | sudo tee /etc/apt/sources.list.d/github-cli.list >/dev/null \
  && sudo apt update && sudo apt install gh
rm -f /tmp/githubcli.gpg
```

### Rename the server

To rename the server later, as `app`: `sudo hostnamectl set-hostname <name>`, update the `127.0.1.1` line in `/etc/hosts` and the names in the cloud-init file, then `sudo tailscale set --hostname=<name>`, and update the machine in herdr.

### Change the SSH port

To change the SSH port, edit `/etc/ssh/sshd_config.d/00-secure-ubuntu-server.conf`, the UFW rules, `/etc/fail2ban/jail.d/secure-ubuntu-server.local` and the port in the tailnet policy. Copies of files the scripts replaced are kept under `/var/backups/secure-ubuntu-server/`.

## Memory overcommit

`harden.sh` sets `vm.overcommit_memory = 1` in `/etc/sysctl.d/90-secure-ubuntu-server.conf`. It's workload tuning for services like Redis, not a security setting.
