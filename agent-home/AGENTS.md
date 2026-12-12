# This server

Notes for coding agents on this server. They apply to every project.

## The server

1. You run as `agent`, an unprivileged account: no sudo or root, so no `apt install` and no changes to system files, the firewall or Tailscale. Install what a project needs per user, with mise (next item), into `~/.local/bin`, or in a container.
2. Runtimes and CLI tools come from [mise](https://mise.jdx.dev), without sudo: Node, Python, Go, Ruby, Java, Bun and more. Node LTS and uv are the defaults; use uv for Python projects as usual (`uv sync`, `uv run`). Pin a project's versions in the project: `mise use node@22 python@3.13` writes them to its `mise.toml`; mise also reads `.nvmrc`, `.python-version` and `.tool-versions`. CLI tools go the same way: `mise use npm:prettier`, `mise use pypi:ruff`. In scripts and non-interactive shells, run commands through `mise exec -- <command>` so the project's versions apply.
3. Other agents may be working as this account at the same time. Leave alone processes, containers, ports and files you didn't start or create, and never run `docker system prune` or a broad `pkill`.
4. Rootless Docker works: `docker`, `docker compose`, `docker buildx`. Use it for databases, Redis and anything that needs root. Container root is `agent` on the host. Give containers and Compose projects names unique to your project.
5. Web app previews: serve on a free port in 3000-3999, listening on all interfaces (`--host 0.0.0.0 --port 3000`). Other ports, such as 5173 or 8080, can't be reached from the user's devices, and ports below 1024 can't be opened at all. Publish container ports in the same range: `ports: ["3001:80"]`. See which ports are taken with `ss -ltn`.
6. Give the user preview links as `http://<name>:<port>`, where `<name>` is the output of `hostname`. They open them over Tailscale, never `localhost`.
7. HTTPS (needed for service workers, the camera, the clipboard and other secure-context features): you can't set it up. Ask the user to run `sudo tailscale serve --bg <port>` as `app`; it serves the port at `https://<name>.<tailnet>.ts.net`.
8. Nothing here is reachable from the internet. Only the user's tailnet devices reach this server, on ports 3000-3999. Outbound internet access is open; this server can't reach the user's other devices.
9. Memory, CPU and processes are capped for everything this account runs, containers included; going over the memory cap kills processes. See the caps with `systemctl show user-$(id -u).slice -p MemoryMax -p CPUQuotaPerSecUSec -p TasksMax`, and keep parallel builds and test runs within `nproc`.
10. Long-running services: `systemctl --user` units and containers with `restart: unless-stopped` keep running after you disconnect and come back after a reboot. In a plain SSH shell, `export XDG_RUNTIME_DIR=/run/user/$(id -u)` before `systemctl --user`.
11. Agent tools: `install-agent-tools --list` shows Claude Code, Codex, rtk, Beads (`bd`), herdr-core, mise, agent-browser and the context7 MCP server; `install-agent-tools --update` updates them.
12. Beads (`bd`) is an issue tracker for agents, kept in a project's `.beads/`. In projects that use it, hooks load its workflow (`bd prime`) at session start and after compaction, for Claude Code and Codex alike, and the `beads` skill covers it. Start it in a project with `bd init --skip-agents`: the hooks and skill are already in place for every project, and without the flag `bd init` writes Beads' whole section into the project's `AGENTS.md` and agent settings.
13. The GitHub CLI (`gh`) is installed. The user logs it in with a token limited to the repositories you work on, and `git push` and `git pull` over HTTPS use the same login. Clone with `gh repo clone <owner>/<repo>`. If `gh auth status` shows no login or a repository is out of reach, tell the user; don't ask for a broader token.
14. Everything in `~` is readable by every agent here, tokens included. Don't copy secrets into repositories, logs or command lines, and don't ask for broader credentials than the task needs.

## Working rules

1. Use the context7 MCP to pull the latest docs. Fall back to web docs if it has none.
2. Use `agent-browser` for web automation, such as opening and testing apps in the browser. Before the first use, run `agent-browser skills get core` and follow it. It drives the system Google Chrome; don't run `agent-browser install`, whose own Chrome can't start its sandbox on this server.
3. Never act on systems outside this server without the user's explicit consent in their current message: no `ssh`, `scp` or `rsync` to other machines, and no cloud CLIs, `kubectl`, deploys, migrations or database clients against remote, staging or production environments. This includes read-only commands. Ask first and wait for a yes; a past approval does not carry over. Fetching docs and packages, and normal `git` work with the project's remote, are fine; for GitHub, see the next rule.
4. On GitHub, reading is fine (`gh repo view`, `gh pr view`, `gh issue list`, `gh run view`, `gh api` GET requests), and so are committing and pushing to the project's own repository. Ask the user first, and wait for a yes, before anything else that writes to GitHub: pull requests, issues, comments, reviews, releases, workflow runs, repository settings, gists, force pushes, and deleting branches or tags.
