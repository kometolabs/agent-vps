# Rolling out updates

`setup-agent-server.sh` is one-shot. Never rerun it on an existing server. Apply updates by hand with the commands below. Replace `20202` with your SSH port.

## Who does what

| Who | What they do |
| --- | --- |
| **You on your laptop** | Connect with Tailscale: `ssh -p 20202 app@<server-name>`, or open a herdr terminal on the server |
| **`app` on the server** | Download the revision, update host packages, install `/usr/local/bin/install-agent-tools` and `/usr/local/sbin/update-chrome-headless-shell`, copy `agent-home/` into `/home/agent` as `agent`, refresh notes links |
| **`agent` on the server** | Run `install-agent-tools`, `install-agent-tools --update`, `--list`, `hc update`, and log in to agents |
| **`root` on the server** | Provider console recovery only |

`app` writes `/home/agent` with `sudo -u agent`, never as root. `agent` never uses `sudo`. `install-agent-tools` refuses root and accounts with sudo or Docker access.

## Routine maintenance

As `app`:

```bash
sudo apt update && sudo apt upgrade
```

As `agent`:

```bash
install-agent-tools --update
hc update
```

## Roll out a release

Run steps 1 to 5 as `app`.

1. Download the target revision and extract it. Use `main`, a release tag such as `agent-v1.1.0`, or a commit SHA.

   ```bash
   REV=main
   cd ~
   curl -fsSL -o ~/agent-vps.tar.gz "https://github.com/kometolabs/agent-vps/archive/${REV}.tar.gz"
   rm -rf ~/agent-vps && mkdir -p ~/agent-vps
   tar -xzf ~/agent-vps.tar.gz -C ~/agent-vps --strip-components=1
   ```

2. Install the tools script:

   ```bash
   sudo install -m 0755 -o root -g root ~/agent-vps/install-agent-tools.sh /usr/local/bin/install-agent-tools
   ```

3. Install the browser updater and run it. `--install` rewrites its AppArmor profile and daily timer, so repeating it is safe; on a server that still has Google Chrome from apt, it adds Chrome's headless shell next to it. To remove Google Chrome afterwards, see [operations](operations.md#switch-older-servers-to-chromes-headless-shell).

   ```bash
   sudo apt install unzip
   sudo install -m 0755 -o root -g root ~/agent-vps/update-chrome-headless-shell.sh /usr/local/sbin/update-chrome-headless-shell
   sudo update-chrome-headless-shell --install
   ```

4. Copy `agent-home/` into `agent`'s home as `agent`:

   ```bash
   cd ~/agent-vps/agent-home
   while IFS= read -r file; do
     sudo -u agent mkdir -p "/home/agent/$(dirname "$file")"
     sudo -u agent tee "/home/agent/$file" >/dev/null < "$file"
   done < <(find . -type f -printf '%P\n' | LC_ALL=C sort)
   ```

5. Refresh the agent notes links:

   ```bash
   sudo -u agent mkdir -p /home/agent/.codex /home/agent/.config/opencode /home/agent/.claude /home/agent/.pi/agent
   sudo -u agent ln -sfn ../AGENTS.md /home/agent/.codex/AGENTS.md
   sudo -u agent ln -sfn ../../AGENTS.md /home/agent/.config/opencode/AGENTS.md
   sudo -u agent ln -sfn ../../AGENTS.md /home/agent/.pi/agent/AGENTS.md
   printf '%s\n' 'Notes on this server for every agent, shared with Codex, OpenCode and Pi through their global instruction files:' '@~/AGENTS.md' | sudo -u agent tee /home/agent/.claude/CLAUDE.md >/dev/null
   ```

6. As `agent`, in a herdr terminal or `ssh agent@<server-name>`, install and update tools:

   ```bash
   install-agent-tools
   install-agent-tools --update
   install-agent-tools --list
   ```

   Log in to any new tools. For OpenCode, run `opencode`, then `/connect`. For Pi, run `pi`, then `/login`. For Codex, run `codex login --device-auth`, start `codex`, and trust changed Beads hooks when prompted. For `gh`, follow [GitHub access](agent-tools.md#github-access).

7. As `app`, clean up:

   ```bash
   rm -rf ~/agent-vps ~/agent-vps.tar.gz
   ```

Verification is `install-agent-tools --list` showing no `FAILED` entries. Reboot only if `/run/reboot-required` exists.

## Older servers and recovery

For servers set up before `agent-home/`, Chrome's headless shell, `gh`, OpenCode, or Pi, follow [operations](operations.md#changing-things-later). For lost access or a misbehaving agent, use [recovery](operations.md#recovery). If an update breaks something, fix forward or reinstall the previous known-good revision.
