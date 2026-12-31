#!/usr/bin/env bash

#
# Installs the coding agent tools for the agent account: Claude Code, Codex,
# OpenCode (opencode), Pi (pi), Beads (bd), herdr-core (hc), mise with Node LTS
# and uv, and agent-browser, and registers the context7 and depguard MCP
# servers with the agents. Each comes from its vendor's official installer or
# package and lands in the account's home, without sudo. Optional: the tools
# can also be installed by hand, as the README shows.
#
# Usage: install-agent-tools [--only claude,codex,opencode,pi,beads,herdr,mise,agent-browser,context7,depguard] [--update]
#    or: install-agent-tools --list
#
# Run it as the agent account, for example in a herdr terminal, never as root
# or an administrator: the installers run with the account's access, and so do
# the agents they install. Tools already installed are skipped; --update runs
# their installers again. Selecting beads also hooks it into Claude Code
# and Codex, when they are installed. Selecting codex also writes its
# rules for the commands that can't run in its sandbox. context7 asks for an optional API
# key, or reads CONTEXT7_API_KEY. Logging in to Claude Code, Codex, OpenCode and Pi
# stays manual (see the README).
#
# setup-agent-server.sh copies this script to /usr/local/bin/install-agent-tools.
# It also runs on its own: bash install-agent-tools.sh
#
# Adding a tool: append its name to AGENT_TOOLS, give its command in
# tool_command and write an install_<name> function (hyphens in the name
# become underscores).
#
# Everything below is defined in functions and tools_main runs on the last
# line, so a truncated download runs nothing.
#

# Agents come before beads and the MCP servers, which hook into them. mise
# comes before Pi and agent-browser, which run on its Node.
readonly -a AGENT_TOOLS=(claude codex opencode mise pi beads herdr agent-browser context7 depguard)
readonly CLAUDE_INSTALLER_URL="https://claude.ai/install.sh"
readonly CODEX_INSTALLER_URL="https://chatgpt.com/codex/install.sh"
readonly OPENCODE_INSTALLER_URL="https://opencode.ai/v2/install"
readonly PI_INSTALLER_URL="https://pi.dev/install.sh"
readonly BEADS_INSTALLER_URL="https://raw.githubusercontent.com/gastownhall/beads/main/scripts/install.sh"
readonly HERDR_INSTALLER_URL="https://releases.herdr.dev/core/install.sh"
readonly MISE_INSTALLER_URL="https://mise.run"
readonly MISE_NODE="node@lts"
# Global defaults: Node for agent-browser and npm tools, uv for Python.
readonly -a MISE_DEFAULTS=("$MISE_NODE" uv@latest)
# shellcheck disable=SC2016 # expanded by ~/.bashrc, not here
readonly MISE_ACTIVATION='eval "$(~/.local/bin/mise activate bash)"'
readonly CONTEXT7_URL="https://mcp.context7.com/mcp"
# Kept on one version on purpose: depguard's MCP server runs from npx through
# mise, and a pinned version avoids running whatever is newest. --update moves
# to this.
readonly DEPGUARD_VERSION="1.28.0"
# Chrome's headless shell, which setup-agent-server.sh installs and a daily
# timer keeps current. agent-browser reads its browser from its user config.
readonly AGENT_BROWSER_CHROME="/opt/chrome-headless-shell/current/chrome-headless-shell"

TOOLS_WORK_DIR=""
TOOLS_UPDATE=0
TOOLS_LIST_ONLY=0
TOOLS_SELECTED=()
TOOLS_RESULTS=()
TOOLS_FAILED=()
LOCAL_BIN_ON_PATH=1
CONTEXT7_KEYLESS=0

# ---------------------------------------------------------
# Helpers
# ---------------------------------------------------------

tools_log() { printf '==> %s\n' "$*"; }

tools_warn() { printf 'Warning: %s\n' "$*" >&2; }

tools_die() {
    printf 'Error: %s\n' "$*" >&2
    exit 1
}

tools_on_error() {
    local status=$? line=$1 command=$2
    printf 'Error: "%s" failed with status %s on line %s.\n' "$command" "$status" "$line" >&2
}

tools_cleanup() {
    if [[ -n $TOOLS_WORK_DIR && -d $TOOLS_WORK_DIR ]]; then
        rm -rf -- "$TOOLS_WORK_DIR"
    fi
}

# Keep downloads in the user's cache by default: curl may not be able to
# write to the system /tmp even when it has free space. Export the same
# temporary root for vendor installers, which make their own scratch files.
# The root stays available after cleanup for any processes they start.
tools_prepare_work_dir() {
    local temp_root="${TMPDIR:-${XDG_CACHE_HOME:-${HOME}/.cache}/install-agent-tools}"
    mkdir -p -- "$temp_root" || tools_die "Cannot create temporary directory ${temp_root}."
    temp_root=$(cd -- "$temp_root" && pwd -P) \
        || tools_die "Cannot access temporary directory ${temp_root}."
    TOOLS_WORK_DIR=$(mktemp -d "${temp_root}/run.XXXXXXXXXX") \
        || tools_die "Cannot create an installer working directory in ${temp_root}."
    export TMPDIR="$temp_root"
}

# Downloads $1 to $2 over HTTPS with bounded timeouts.
tools_download() {
    curl --fail --silent --show-error --location --proto '=https' --tlsv1.2 \
        --connect-timeout 10 --max-time 120 --retry 3 --output "$2" "$1"
}

tools_usage() {
    local names
    names=$(IFS=,; printf '%s' "${AGENT_TOOLS[*]}")
    cat <<EOF
Usage: install-agent-tools [--only TOOLS] [--update]
       install-agent-tools --list

Installs coding agent tools for this account into ~/.local/bin, without sudo.

  --only TOOLS  Comma-separated tools from: ${names} (default: all)
  --update      Run the installers again for tools already installed
  --list        Show which tools are installed, and change nothing
  -h, --help    Show this help
EOF
}

# ---------------------------------------------------------
# Tools
# ---------------------------------------------------------

# Prints the command a tool installs, or nothing for an MCP server
# registered with the agents rather than a command; fails for an unknown tool.
tool_command() {
    case $1 in
        claude) echo claude ;;
        codex) echo codex ;;
        opencode) echo opencode ;;
        pi) echo pi ;;
        beads) echo bd ;;
        herdr) echo hc ;;
        mise) echo mise ;;
        agent-browser) echo agent-browser ;;
        context7 | depguard) echo ;;
        *) return 1 ;;
    esac
}

tool_installed() {
    local command
    command=$(tool_command "$1") || return 1
    if [[ -z $command ]]; then
        case $1 in
            context7) context7_registered ;;
            depguard) depguard_registered ;;
            *) return 1 ;;
        esac
        return
    fi
    command -v "$command" >/dev/null 2>&1
}

# Succeeds when the MCP server $1 is registered with every agent installed,
# and at least one is. $2 and $3 check OpenCode's and Pi's persisted config.
mcp_registered() {
    local server=$1 opencode_check=$2 pi_check=$3 agents=0
    if tool_installed claude; then
        agents=1
        claude mcp get "$server" >/dev/null 2>&1 || return 1
    fi
    if tool_installed codex; then
        agents=1
        codex mcp get "$server" >/dev/null 2>&1 || return 1
    fi
    if tool_installed opencode; then
        agents=1
        "$opencode_check" || return 1
    fi
    if tool_installed pi; then
        agents=1
        "$pi_check" || return 1
    fi
    ((agents == 1))
}

# Succeeds when context7 is registered with every agent installed, and at
# least one is.
context7_registered() {
    mcp_registered context7 opencode_context7_registered pi_context7_registered
}

# Succeeds when depguard is registered with every agent installed, and at
# least one is.
depguard_registered() {
    mcp_registered depguard opencode_depguard_registered pi_depguard_registered
}

# Checks persisted global config through OpenCode's JSON output, so JSONC
# stays OpenCode's responsibility. A fresh server avoids cached config and
# the empty MCP listing while a cold server initializes. Only global source
# documents count, even when the home directory has a project config.
# Returns 2 when config cannot be read, rather than treating it as absent.
opencode_mcp_registered() {
    local server=$1 config directory status
    if ! command -v jq >/dev/null 2>&1; then
        tools_warn "Checking OpenCode's ${server} registration needs jq, which is not installed."
        return 2
    fi
    directory=$(realpath -ms -- "$(opencode_config_dir)") || return 2
    config=$(cd "$HOME" && opencode --standalone debug config 2>/dev/null) || return 2
    if jq -e --arg json "${directory}/opencode.json" --arg jsonc "${directory}/opencode.jsonc" \
        --arg server "$server" '
        if type != "array" then error("Expected OpenCode config source documents")
        else any(.[];
            .type == "document" and (.path == $json or .path == $jsonc)
            and ((.info.mcp.servers // {}) | has($server)))
        end
    ' <<<"$config" >/dev/null 2>&1; then
        return 0
    else
        status=$?
        if ((status == 1)); then return 1; fi
        return 2
    fi
}

opencode_context7_registered() { opencode_mcp_registered context7; }

opencode_depguard_registered() { opencode_mcp_registered depguard; }

opencode_config_dir() { printf '%s/opencode' "${XDG_CONFIG_HOME:-${HOME}/.config}"; }

pi_config_dir() { printf '%s' "${PI_CODING_AGENT_DIR:-${HOME}/.pi/agent}"; }

# Pi's MCP CLI owns mcp.json. Reading the file directly keeps status checks
# offline: `pi mcp list` connects to every configured server.
pi_context7_registered() {
    local config
    config="$(pi_config_dir)/mcp.json"
    if ! command -v jq >/dev/null 2>&1; then
        tools_warn "Checking Pi's context7 registration needs jq, which is not installed."
        return 2
    fi
    if [[ ! -e $config ]]; then return 1; fi
    jq -e '.mcpServers.context7.url == "https://mcp.context7.com/mcp"' "$config" >/dev/null 2>&1
    local status=$?
    if ((status == 1)); then return 1; fi
    if ((status != 0)); then return 2; fi
}

pi_depguard_registered() {
    local config
    config="$(pi_config_dir)/mcp.json"
    if ! command -v jq >/dev/null 2>&1; then
        tools_warn "Checking Pi's depguard registration needs jq, which is not installed."
        return 2
    fi
    if [[ ! -e $config ]]; then return 1; fi
    jq -e '.mcpServers.depguard | type == "object"' "$config" >/dev/null 2>&1
    local status=$?
    if ((status == 1)); then return 1; fi
    if ((status != 0)); then return 2; fi
}

# Prints the tools named in $1, a comma-separated list, one per line and in
# AGENT_TOOLS order, so beads comes after the agents it hooks into. Fails on an
# empty list or an unknown or empty name.
select_tools() {
    local tool known
    local -a names=()
    IFS=, read -ra names <<<"$1"
    ((${#names[@]} > 0)) || return 1
    for tool in "${names[@]}"; do
        tool_command "$tool" >/dev/null || return 1
    done
    for known in "${AGENT_TOOLS[@]}"; do
        for tool in "${names[@]}"; do
            if [[ $tool == "$known" ]]; then
                printf '%s\n' "$known"
                break
            fi
        done
    done
}

parse_tools_args() {
    local only="" only_set=0 selected names
    while (($# > 0)); do
        case $1 in
            --only)
                (($# >= 2)) || tools_die "--only needs a list of tools, for example --only claude,codex."
                only=$2
                only_set=1
                shift
                ;;
            --only=*)
                only=${1#--only=}
                only_set=1
                ;;
            --update) TOOLS_UPDATE=1 ;;
            --list) TOOLS_LIST_ONLY=1 ;;
            -h | --help)
                tools_usage
                exit 0
                ;;
            *) tools_die "Unknown option '$1'. Run install-agent-tools --help." ;;
        esac
        shift
    done
    names=$(IFS=,; printf '%s' "${AGENT_TOOLS[*]}")
    if ((only_set == 0)); then
        only=$names
    fi
    selected=$(select_tools "$only") \
        || tools_die "Unknown tool in '${only}'. Choose from: ${names}."
    mapfile -t TOOLS_SELECTED <<<"$selected"
}

# ---------------------------------------------------------
# Checks
# ---------------------------------------------------------

# Prints the first group in $1 (space-separated) that gives root or
# administrator access, and fails when there is none.
admin_group() {
    local group
    for group in $1; do
        case $group in
            root | sudo | admin | wheel | docker)
                printf '%s' "$group"
                return 0
                ;;
        esac
    done
    return 1
}

# The installers run with this account's access, and so does every agent they
# install, so the account must be the sandboxed one. sudo rights can come from
# a sudoers file rather than a group, as app's do, so sudo itself is asked.
check_tools_account() {
    local group
    ((EUID != 0)) || tools_die "Run install-agent-tools as the agent account, not as root."
    if command -v sudo >/dev/null 2>&1 && sudo -n true >/dev/null 2>&1; then
        tools_die "This account can use sudo. Run install-agent-tools as the sandboxed agent account, for example in a herdr terminal."
    fi
    if group=$(admin_group "$(id -nG)"); then
        tools_die "This account is in the '${group}' group. Run install-agent-tools as the sandboxed agent account, for example in a herdr terminal."
    fi
    command -v curl >/dev/null 2>&1 || tools_die "curl is not installed."
}

# The installers put their commands in ~/.local/bin. Ubuntu's ~/.profile adds
# it to PATH at login, but only once it exists, so a shell started before the
# first install does not have it yet.
use_local_bin() {
    local bin="${HOME}/.local/bin"
    case ":${PATH}:" in
        *":${bin}:"*) ;;
        *)
            LOCAL_BIN_ON_PATH=0
            PATH="${bin}:${PATH}"
            ;;
    esac
}

# ---------------------------------------------------------
# Installers
# ---------------------------------------------------------

# Succeeds when $1 starts with a #! line, so an HTML error page or an empty
# download is never run.
looks_like_shell_script() {
    [[ -s $1 && $(head -c 2 "$1") == '#!' ]]
}

# Downloads the installer at $2 for tool $1 and runs it with the shell $3, with
# any VAR=value settings after it in its environment. Downloading first means
# a dropped connection cannot run half an installer.
run_installer() {
    local tool=$1 url=$2 shell=$3 file download_status=0
    shift 3
    file="${TOOLS_WORK_DIR}/${tool}-install.sh"
    tools_download "$url" "$file" || download_status=$?
    if ((download_status != 0)); then
        tools_warn "Could not download the ${tool} installer from ${url} to ${file} (curl exit ${download_status})."
        if ((download_status == 23)); then
            tools_warn "curl could not write the local download file. Check free space, inodes, write permissions and whether curl can access that temporary directory."
        fi
        return 1
    fi
    if ! looks_like_shell_script "$file"; then
        tools_warn "The ${tool} installer from ${url} is not a shell script."
        return 1
    fi
    (cd "$HOME" && env "$@" "$shell" "$file")
}

install_claude() { run_installer claude "$CLAUDE_INSTALLER_URL" bash; }

# CODEX_NON_INTERACTIVE skips the installer's questions.
install_codex() { run_installer codex "$CODEX_INSTALLER_URL" sh CODEX_NON_INTERACTIVE=1; }

# OpenCode installs its native binary into ~/.opencode/bin and adds that
# directory to PATH in ~/.bashrc, which non-interactive shells never source.
# Link it into ~/.local/bin, which the other tools use and Ubuntu's ~/.profile
# adds at login, so every shell finds it. It downloads a platform binary, so
# it needs an x86-64 CPU with SSE4.2 and POPCNT (AVX2 on older Macs); on an
# unsupported CPU the installer fails and opencode is reported FAILED rather
# than left as a binary that won't start.
install_opencode() {
    run_installer opencode "$OPENCODE_INSTALLER_URL" bash || return 1
    [[ -x "${HOME}/.opencode/bin/opencode" ]] || return 1
    mkdir -p "${HOME}/.local/bin" || return 1
    ln -sfn -- "${HOME}/.opencode/bin/opencode" "${HOME}/.local/bin/opencode" || return 1
    hash -r
    command -v opencode >/dev/null 2>&1
}

# Pi's managed installer pins its dependencies and puts pi in ~/.pi/agent/bin.
# In a non-interactive shell its Node 22.19+ check cannot see mise's shims, so
# give it mise's Node PATH when no other Node is installed. Link pi into
# ~/.local/bin so non-interactive shells find it too.
install_pi() {
    if ! command -v node >/dev/null 2>&1 || ! command -v npm >/dev/null 2>&1; then
        if ! tool_installed mise; then
            tools_warn "Pi needs Node.js 22.19 or newer. Install mise first: install-agent-tools --only mise,pi"
            return 1
        fi
        # shellcheck disable=SC2016 # the child shell reports mise's PATH
        PATH=$(mise exec "$MISE_NODE" -- sh -c 'printf %s "$PATH"') || return 1
    fi
    run_installer pi "$PI_INSTALLER_URL" sh || return 1
    [[ -x "${HOME}/.pi/agent/bin/pi" ]] || return 1
    mkdir -p "${HOME}/.local/bin" || return 1
    ln -sfn -- "${HOME}/.pi/agent/bin/pi" "${HOME}/.local/bin/pi" || return 1
    hash -r
    command -v pi >/dev/null 2>&1
}

# Beads (bd) is an issue tracker for agents. Its installer checks the
# release's checksum and puts bd in ~/.local/bin, as /usr/local/bin is not
# writable here. bd's usage metrics are on until turned off, so turning them
# off is the first thing bd runs (`bd metrics on` opts in later); it also
# shows that this release starts on this server's CPU.
install_beads() {
    run_installer beads "$BEADS_INSTALLER_URL" bash || return 1
    hash -r
    if ! bd metrics off </dev/null >/dev/null; then
        tools_warn "bd was installed but does not run here; see its error above."
        return 1
    fi
}

# On an update, the installer swaps hc the planned way, so herdr's terminals
# and the agents in them keep running.
install_herdr() { run_installer herdr "$HERDR_INSTALLER_URL" sh; }

# Adds mise's activation to ~/.bashrc once. It puts the versions a project
# asks for on PATH in interactive shells, such as herdr's terminals, and the
# agents started there inherit them.
activate_mise_in_bashrc() {
    local rc="${HOME}/.bashrc"
    if grep -qxF "$MISE_ACTIVATION" "$rc" 2>/dev/null; then
        return 0
    fi
    printf '\n# mise: language runtimes per user and project (added by install-agent-tools)\n%s\n' \
        "$MISE_ACTIVATION" >>"$rc"
}

# mise installs language runtimes and CLI tools per user and per project
# (Node, Python, Go and more), without sudo. Its installer puts it in
# ~/.local/bin. Node LTS and uv become the defaults: Node for agent-browser
# and other npm tools, uv for Python projects and mise's pypi: tools.
install_mise() {
    run_installer mise "$MISE_INSTALLER_URL" sh || return 1
    hash -r
    activate_mise_in_bashrc || return 1
    (cd "$HOME" && mise use --global "${MISE_DEFAULTS[@]}")
}

# agent-browser installs with npm: npm from PATH if there is one, otherwise
# mise's Node LTS. --prefix puts it in ~/.local, so it stays when the default
# Node version changes. npm blocks packages' install scripts unless allowed;
# agent-browser's links ~/.local/bin/agent-browser straight to its native
# binary, so it runs without Node on PATH. It drives the Chrome headless shell
# that setup-agent-server.sh installs: the Chrome `agent-browser install`
# downloads has no AppArmor profile, so Ubuntu blocks its sandbox.
install_agent_browser() {
    local -a npm=(npm)
    if ! command -v npm >/dev/null 2>&1; then
        if ! tool_installed mise; then
            tools_warn "agent-browser needs Node.js. Install mise first: install-agent-tools --only mise,agent-browser"
            return 1
        fi
        npm=(mise exec "$MISE_NODE" -- npm)
    fi
    (cd "$HOME" && "${npm[@]}" install --global --prefix "${HOME}/.local" --allow-scripts=agent-browser agent-browser) || return 1
    if [[ -x $AGENT_BROWSER_CHROME ]]; then
        use_chrome_headless_shell "${HOME}/.agent-browser/config.json" || return 1
    elif ! command -v google-chrome-stable >/dev/null 2>&1; then
        tools_warn "Chrome's headless shell is not installed, so agent-browser has no browser to drive. The README shows how to install it."
    fi
}

# Points agent-browser at Chrome's headless shell in its user config $1. A
# browser the config already names is kept.
use_chrome_headless_shell() {
    if ! command -v jq >/dev/null 2>&1; then
        tools_warn "Pointing agent-browser at Chrome's headless shell needs jq, which is not installed."
        return 1
    fi
    # shellcheck disable=SC2016 # expanded by jq, not here
    if ! mkdir -p -- "$(dirname -- "$1")" \
        || ! rewrite_json_file "$1" jq --arg browser "$AGENT_BROWSER_CHROME" '.executablePath //= $browser'; then
        tools_warn "Could not point agent-browser at Chrome's headless shell in $1."
        return 1
    fi
}

validate_context7_key() { [[ $1 =~ ^[A-Za-z0-9._-]{8,}$ ]]; }

codex_dir() { printf '%s' "${CODEX_HOME:-${HOME}/.codex}"; }

codex_config_file() { printf '%s/config.toml' "$(codex_dir)"; }

# Prints Codex's config table for context7, with the API key in $1 if any.
render_codex_context7() {
    printf '\n[mcp_servers.context7]\nurl = "%s"\n' "$CONTEXT7_URL"
    if [[ -n $1 ]]; then
        printf 'http_headers = { "Authorization" = "Bearer %s" }\n' "$1"
    fi
}

# Registers context7 with Claude Code at user scope. Without a new key, a
# registration that exists is kept as it is, with any key it has.
register_context7_claude() {
    local -a header=()
    if claude mcp get context7 >/dev/null 2>&1; then
        if [[ -z $1 ]]; then
            tools_log "context7 is already registered with Claude Code"
            return 0
        fi
        claude mcp remove --scope user context7 >/dev/null || return 1
    fi
    if [[ -n $1 ]]; then
        header=(--header "Authorization: Bearer $1")
    else
        CONTEXT7_KEYLESS=1
    fi
    tools_log "Registering context7 with Claude Code"
    # --header takes several values, so it goes last, after the name and URL.
    claude mcp add --scope user --transport http context7 "$CONTEXT7_URL" "${header[@]}"
}

# Registers context7 with Codex by writing its config table directly:
# `codex mcp add --url` starts a browser login when a server offers OAuth,
# which a headless server can't finish. Keeps an existing registration
# without a new key, like register_context7_claude.
register_context7_codex() {
    local config
    config=$(codex_config_file)
    if codex mcp get context7 >/dev/null 2>&1; then
        if [[ -z $1 ]]; then
            tools_log "context7 is already registered with Codex"
            return 0
        fi
        codex mcp remove context7 >/dev/null || return 1
    fi
    tools_log "Registering context7 with Codex"
    if [[ -z $1 ]]; then
        CONTEXT7_KEYLESS=1
    fi
    mkdir -p "$(dirname "$config")" || return 1
    render_codex_context7 "$1" >>"$config"
}

# OpenCode's MCP CLI edits JSON/JSONC itself, preserving comments and other
# settings. Adding a server does not start OAuth; authentication is separate.
# Keeps an existing registration without a new key, like the other agents.
register_context7_opencode() {
    local directory key=$1 status
    local -a header=()
    if [[ -z $key ]]; then
        if opencode_context7_registered; then
            tools_log "context7 is already registered with OpenCode"
            return 0
        else
            status=$?
            if ((status != 1)); then
                tools_warn "Could not read OpenCode's global config; its registration was left alone."
                return 1
            fi
        fi
    fi
    directory=$(opencode_config_dir)
    # The CLI writes JSON first when both files exist, although JSONC takes
    # precedence at runtime. Do not silently update an overridden entry.
    if [[ -f ${directory}/opencode.json && -f ${directory}/opencode.jsonc ]]; then
        tools_warn "OpenCode has both ${directory}/opencode.json and opencode.jsonc. Consolidate them into one global config before updating context7: its MCP CLI writes JSON first, while JSONC takes precedence."
        return 1
    fi
    mkdir -p -- "$directory" || return 1
    if [[ -n $key ]]; then
        header=(--header "Authorization=Bearer $key")
    else
        CONTEXT7_KEYLESS=1
    fi
    tools_log "Registering context7 with OpenCode"
    (cd "$HOME" && opencode mcp add context7 --global --url "$CONTEXT7_URL" "${header[@]}")
}

# Pi's CLI preserves the rest of mcp.json and adding a server does not connect.
# Keep an existing registration when no new key was supplied, as for the others.
register_context7_pi() {
    local key=$1 status
    local -a header=()
    if [[ -z $key ]]; then
        if pi_context7_registered; then
            tools_log "context7 is already registered with Pi"
            return 0
        else
            status=$?
            if ((status != 1)); then
                tools_warn "Could not read Pi's mcp.json; its registration was left alone."
                return 1
            fi
        fi
    fi
    if [[ -n $key ]]; then
        header=(--header "Authorization=Bearer $key")
    else
        CONTEXT7_KEYLESS=1
    fi
    tools_log "Registering context7 with Pi"
    (cd "$HOME" && pi mcp add context7 --url "$CONTEXT7_URL" "${header[@]}")
}

# Registers the hosted context7 MCP server, for current library docs, with the
# installed agents. Its anonymous rate limits are low; a free API key from
# context7.com/dashboard raises them. The key comes from CONTEXT7_API_KEY or
# is asked for without showing it, and Enter skips it. It is stored in the
# agents' config files, like their logins.
install_context7() {
    local key=${CONTEXT7_API_KEY:-} status=0
    if ! tool_installed claude && ! tool_installed codex && ! tool_installed opencode && ! tool_installed pi; then
        tools_warn "context7 is registered with Claude Code, Codex, OpenCode or Pi; install one of them first."
        return 1
    fi
    if [[ -z $key && -t 0 ]]; then
        read -rsp "Context7 API key from context7.com/dashboard (optional, Enter to skip): " key || key=""
        echo
    fi
    if [[ -n $key ]] && ! validate_context7_key "$key"; then
        tools_warn "That does not look like a Context7 API key."
        return 1
    fi
    if tool_installed claude; then
        register_context7_claude "$key" || status=1
    fi
    if tool_installed codex; then
        register_context7_codex "$key" || status=1
    fi
    if tool_installed opencode; then
        register_context7_opencode "$key" || status=1
    fi
    if tool_installed pi; then
        register_context7_pi "$key" || status=1
    fi
    return "$status"
}

# Prints the command the agents start depguard's MCP server with, one word
# per line. Each agent starts it with the PATH the agent inherited, and
# mise's Node is on PATH only in shells that ran mise's activation from
# ~/.bashrc, which non-interactive shells skip. So npx runs through mise by
# its full path, with Node LTS. -C starts it in the home directory instead
# of the project: mise exec trusts the config it loads, so in a project it
# would run that project's mise hooks and env scripts at every session start.
depguard_command() {
    printf '%s\n' "${HOME}/.local/bin/mise" -C "$HOME" exec "$MISE_NODE" -- \
        npx -y "depguard-cli@${DEPGUARD_VERSION}" --mcp
}

# Prints $1 as a TOML basic string.
toml_string() {
    local value=${1//\\/\\\\}
    printf '"%s"' "${value//\"/\\\"}"
}

# Prints Codex's config table for depguard's stdio server.
render_codex_depguard() {
    local word args=""
    local -a command
    mapfile -t command < <(depguard_command)
    for word in "${command[@]:1}"; do
        args+="${args:+, }$(toml_string "$word")"
    done
    printf '\n[mcp_servers.depguard]\ncommand = %s\nargs = [%s]\n' "$(toml_string "${command[0]}")" "$args"
}

# Registers depguard with Claude Code at user scope, replacing an earlier
# registration so an update moves to the pinned version.
register_depguard_claude() {
    local -a command
    mapfile -t command < <(depguard_command)
    if claude mcp get depguard >/dev/null 2>&1; then
        claude mcp remove --scope user depguard >/dev/null || return 1
    fi
    tools_log "Registering depguard with Claude Code"
    claude mcp add --scope user depguard -- "${command[@]}"
}

# Registers depguard with Codex by writing its config table directly, like
# context7, so no CLI starts a login flow. Replaces an earlier registration.
register_depguard_codex() {
    local config
    config=$(codex_config_file)
    if codex mcp get depguard >/dev/null 2>&1; then
        codex mcp remove depguard >/dev/null || return 1
    fi
    tools_log "Registering depguard with Codex"
    mkdir -p "$(dirname "$config")" || return 1
    render_codex_depguard >>"$config"
}

# OpenCode's MCP CLI replaces the entry and preserves the rest of the config.
# Refuses the ambiguous write when both global config files exist, as for
# context7.
register_depguard_opencode() {
    local directory
    local -a command
    mapfile -t command < <(depguard_command)
    directory=$(opencode_config_dir)
    if [[ -f ${directory}/opencode.json && -f ${directory}/opencode.jsonc ]]; then
        tools_warn "OpenCode has both ${directory}/opencode.json and opencode.jsonc. Consolidate them into one global config before updating depguard: its MCP CLI writes JSON first, while JSONC takes precedence."
        return 1
    fi
    mkdir -p -- "$directory" || return 1
    tools_log "Registering depguard with OpenCode"
    (cd "$HOME" && opencode mcp add depguard --global -- "${command[@]}")
}

# Pi's CLI replaces the entry and preserves the rest of mcp.json. Leave a
# malformed config alone, as for context7.
register_depguard_pi() {
    local status=0
    local -a command
    mapfile -t command < <(depguard_command)
    if [[ -e $(pi_config_dir)/mcp.json ]]; then
        pi_depguard_registered || status=$?
        if ((status != 0 && status != 1)); then
            tools_warn "Could not read Pi's mcp.json; its registration was left alone."
            return 1
        fi
    fi
    tools_log "Registering depguard with Pi"
    (cd "$HOME" && pi mcp add depguard -- "${command[@]}")
}

# Registers the depguard MCP server, for auditing npm packages before
# installation, with the installed agents. Its CLI is pinned and runs from
# npx through mise's full path (see depguard_command); --update replaces an
# earlier registration.
install_depguard() {
    local status=0
    if ! tool_installed claude && ! tool_installed codex && ! tool_installed opencode && ! tool_installed pi; then
        tools_warn "depguard is registered with Claude Code, Codex, OpenCode or Pi; install one of them first."
        return 1
    fi
    if tool_installed claude; then
        register_depguard_claude || status=1
    fi
    if tool_installed codex; then
        register_depguard_codex || status=1
    fi
    if tool_installed opencode; then
        register_depguard_opencode || status=1
    fi
    if tool_installed pi; then
        register_depguard_pi || status=1
    fi
    return "$status"
}

codex_rules_file() { printf '%s/rules/agent-vps.rules' "$(codex_dir)"; }

# Prints Codex's rules for the commands ~/AGENTS.md tells agents to use and
# that can't run in Codex's workspace-write sandbox. It has no network, so no
# sockets, not even to localhost, and it keeps .git read-only, so Codex asks
# to run each of these outside it. A rule allows every command that starts
# with its words, so each one ends before the parts that change from run to
# run: paths, refs, container names, browser sessions and ports. Codex checks
# the match and not_match examples when it loads the file.
render_codex_rules() {
    cat <<'EOF'
# Written by install-agent-tools, which replaces this file on every run. Keep
# your own rules in another file here, such as default.rules, where Codex
# saves the commands you approve for good.
#
# Codex's workspace-write sandbox has no network, so no sockets, not even to
# localhost, and keeps .git read-only. These commands can't run in it, and
# Codex runs them outside it without asking. Each rule allows every command
# that starts with its words, so it ends before the parts that change from
# run to run: paths, refs, container names, browser sessions and ports.

# Worktrees, for checking out another branch: they write to .git.
prefix_rule(
    pattern = ["git", "worktree", ["add", "remove"]],
    decision = "allow",
    match = ["git worktree add --detach /tmp/review-1 main", "git worktree remove --force /tmp/review-1"],
    not_match = ["git worktree prune"],
)

# Remote refs: the network.
prefix_rule(
    pattern = ["git", "ls-remote"],
    decision = "allow",
    match = ["git ls-remote origin refs/heads/main"],
    not_match = ["git push origin main"],
)

# Rootless Docker: its socket.
prefix_rule(
    pattern = ["docker"],
    decision = "allow",
    match = ["docker build --tag review-1 .", "docker run --rm -p 3001:80 review-1"],
)

# agent-browser: Chrome and the app it opens.
prefix_rule(
    pattern = ["agent-browser"],
    decision = "allow",
    match = ["agent-browser --session review-1 open http://127.0.0.1:3001"],
)

# Free ports for previews.
prefix_rule(
    pattern = ["ss"],
    decision = "allow",
    match = ["ss -ltn"],
)
EOF
}

# Writes Codex's rules from render_codex_rules to their own file in Codex's
# rules folder, which Codex reads with every other *.rules file there when a
# session starts. The file is replaced in one step on every run, so an update
# brings the current rules; Codex saves the rules you approve in
# default.rules, which is left alone.
write_codex_rules() {
    local file updated
    file=$(codex_rules_file)
    mkdir -p "$(dirname -- "$file")" || return 1
    updated=$(mktemp "${file}.XXXXXX") || return 1
    if ! render_codex_rules >"$updated"; then
        rm -f -- "$updated"
        tools_warn "Could not write Codex's rules to ${file}."
        return 1
    fi
    chmod 0644 -- "$updated"
    mv -f -- "$updated" "$file"
}

# Runs bd with $1 as its home and $1/project as the current folder, so what
# `bd setup` writes lands there and nothing in the real home changes. bd's
# own `--global` setups write Beads' whole section into the agents'
# instruction files (bd 1.3.4 even writes Claude Code's into CLAUDE.md in the
# current folder), so they run here and only their hooks and skill are used.
bd_in_scratch_home() {
    local scratch=$1
    shift
    mkdir -p "${scratch}/project" "${scratch}/.claude" "${scratch}/.codex" || return 1
    (cd "${scratch}/project" && env -u CODEX_HOME HOME="$scratch" XDG_CONFIG_HOME="${scratch}/.config" \
        XDG_DATA_HOME="${scratch}/.local/share" XDG_STATE_HOME="${scratch}/.local/state" \
        XDG_CACHE_HOME="${scratch}/.cache" bd "$@" </dev/null)
}

# Runs bd's setup for Claude Code and Codex in the scratch home $1, after
# turning bd's usage metrics off there, and checks that it wrote what the
# agents get: each one's hooks and the Beads skill, which only Codex's setup
# writes.
beads_scratch_setup() {
    local scratch=$1
    bd_in_scratch_home "$scratch" metrics off >/dev/null || return 1
    bd_in_scratch_home "$scratch" setup claude --global >/dev/null || return 1
    bd_in_scratch_home "$scratch" setup codex --global >/dev/null || return 1
    if [[ ! -f ${scratch}/.claude/settings.json || ! -f ${scratch}/.codex/hooks.json \
        || ! -f ${scratch}/.agents/skills/beads/SKILL.md ]]; then
        tools_warn "bd setup wrote no hooks or no Beads skill."
        return 1
    fi
}

# Reads an agent's hooks file (Claude Code's settings.json or Codex's
# hooks.json) on stdin and prints it with the hooks of $1, the same kind of
# file from `bd setup`, added. Hooks that already run bd are dropped first, so
# an update leaves only the current ones; everything else is kept.
merge_beads_hooks() {
    jq --slurpfile beads "$1" '
        def runs_bd: any(.hooks[]?; (.command // "") | test("(^|/)bd\\s"));
        .hooks = ((.hooks // {}) | map_values(map(select(runs_bd | not))) | with_entries(select(.value != [])))
        | reduce (($beads[0].hooks // {}) | to_entries[]) as $event (.; .hooks[$event.key] += $event.value)
    '
}

# Replaces the JSON file $1 with what the command after it prints, given the
# file on stdin ({} when it is missing or empty). The file is created if
# missing, and replaced in one step, keeping its permissions, if not.
rewrite_json_file() {
    local target updated
    target=$(readlink -f -- "$1") || return 1
    shift
    updated=$(mktemp "${target}.XXXXXX") || return 1
    if ! { if [[ -s $target ]]; then cat -- "$target"; else echo '{}'; fi; } | "$@" >"$updated"; then
        rm -f -- "$updated"
        return 1
    fi
    if [[ -e $target ]]; then
        chmod --reference="$target" -- "$updated"
    fi
    mv -f -- "$updated" "$target"
}

# Adds the hooks in $2 to the hooks file $1.
add_beads_hooks() {
    if ! rewrite_json_file "$1" merge_beads_hooks "$2"; then
        tools_warn "Could not add bd's hooks to $1."
        return 1
    fi
}

# Both agents run as the same account, so bd would record both under its git
# user.name: their claims would look alike, and `bd update --claim` would let
# one take over an issue the other is working on as if it were its own.
# BEADS_ACTOR gives each agent its own name in bd. Claude Code passes the env
# of its settings file $1 to every command it runs. A BEADS_ACTOR already set
# there is kept.
set_claude_beads_actor() {
    if ! rewrite_json_file "$1" jq '.env.BEADS_ACTOR //= "claude"'; then
        tools_warn "Could not set BEADS_ACTOR in $1."
        return 1
    fi
}

# Prints how Codex's config file $1 sets BEADS_ACTOR in shell_environment_policy.set:
# "set" when it does, "table" when it has a [shell_environment_policy.set]
# table without it, "other" when it sets shell_environment_policy.set in
# another form (inline or with dotted keys), and "none" otherwise.
codex_beads_actor_state() {
    awk '
        /^[ \t]*\[/ {
            table = $0
            sub(/^[ \t]*\[+[ \t]*/, "", table)
            sub(/[ \t]*\].*$/, "", table)
            if (table == "shell_environment_policy.set") set_table = 1
            next
        }
        table == "shell_environment_policy.set" && /^[ \t]*"?BEADS_ACTOR"?[ \t]*=/ { actor = 1 }
        table == "shell_environment_policy" && /^[ \t]*"?set"?[ \t]*[.=]/ { other = 1 }
        table == "" && /^[ \t]*"?shell_environment_policy"?[ \t]*[.=]/ { other = 1 }
        END { print (actor ? "set" : other ? "other" : set_table ? "table" : "none") }
    ' "$1"
}

# Gives Codex its own name in bd, as set_claude_beads_actor does for Claude
# Code. Codex has no env setting; it adds shell_environment_policy.set from
# its config file to the environment of the commands it runs. A BEADS_ACTOR
# already set there is kept.
set_codex_beads_actor() {
    local config target state updated line='BEADS_ACTOR = "codex"'
    config=$(codex_config_file)
    mkdir -p "$(dirname -- "$config")" || return 1
    state=none
    if [[ -e $config ]]; then
        state=$(codex_beads_actor_state "$config") || return 1
    fi
    case $state in
        set) ;;
        none) printf '\n[shell_environment_policy.set]\n%s\n' "$line" >>"$config" ;;
        table)
            target=$(readlink -f -- "$config") || return 1
            updated=$(mktemp "${target}.XXXXXX") || return 1
            if ! awk -v line="$line" '{ print }
                !done && /^[ \t]*\[[ \t]*shell_environment_policy\.set[ \t]*\]/ { print line; done = 1 }' \
                "$target" >"$updated"; then
                rm -f -- "$updated"
                tools_warn "Could not set BEADS_ACTOR in ${config}."
                return 1
            fi
            chmod --reference="$target" -- "$updated"
            mv -f -- "$updated" "$target"
            ;;
        *)
            tools_warn "${config} sets shell_environment_policy.set in a form this script doesn't change; add ${line} to it."
            return 1
            ;;
    esac
}

# Copies the Beads skill from the scratch home $2 to the skills folder $1,
# replacing the one an earlier run put there.
install_beads_skill() {
    local skills=$1 scratch=$2
    mkdir -p -- "$skills" || return 1
    rm -rf -- "${skills}/beads" && cp -R -- "${scratch}/.agents/skills/beads" "${skills}/"
}

# Gives one agent Beads: bd's hooks from $2 added to its hooks file $1, and
# the Beads skill from the scratch home $4 in its skills folder $3, replacing
# the one an earlier run put there.
hook_beads_into() {
    local hooks=$1 beads_hooks=$2 skills=$3 scratch=$4
    mkdir -p "$(dirname -- "$hooks")" || return 1
    add_beads_hooks "$hooks" "$beads_hooks" || return 1
    install_beads_skill "$skills" "$scratch"
}

# Earlier runs gave OpenCode and Pi their own copies of the Beads skill, in
# their skills folders. Both also read ~/.agents/skills, where Codex's copy is,
# so Pi warned of a name collision. Removes those copies, which only this
# script wrote.
remove_old_beads_skills() {
    rm -rf -- "$(opencode_config_dir)/skills/beads" "$(pi_config_dir)/skills/beads"
}

# Hooks Beads into Claude Code and Codex when installed, the same way for
# each, so they work alike, and installs bd's Beads skill for OpenCode and Pi.
# Claude Code and Codex get bd's hooks, which load Beads' workflow (`bd prime`)
# at session start and after compaction in projects that use Beads, and their
# own names in bd (BEADS_ACTOR: claude or codex). OpenCode and Pi have no bd
# hooks, so they only get the Beads skill. Codex, OpenCode and Pi all read
# skills from ~/.agents/skills, so they share one copy there; Claude Code
# doesn't read it and gets its own in ~/.claude/skills. Their instruction files
# are left alone; ~/AGENTS.md, which all four read, says that Beads is there.
# bd's usage metrics are turned off. Adding bd's hooks needs jq, which
# harden.sh installs.
hook_beads() {
    local status=0 scratch="${TOOLS_WORK_DIR}/beads-home"
    bd metrics off </dev/null >/dev/null || tools_warn "Could not turn off bd's usage metrics; run bd metrics off."
    if ! tool_installed claude && ! tool_installed codex && ! tool_installed opencode && ! tool_installed pi; then
        return 0
    fi
    if ! command -v jq >/dev/null 2>&1; then
        tools_warn "Hooking Beads into the agents needs jq, which is not installed."
        return 1
    fi
    beads_scratch_setup "$scratch" || return 1
    if tool_installed claude; then
        tools_log "Hooking Beads into Claude Code"
        hook_beads_into "${HOME}/.claude/settings.json" "${scratch}/.claude/settings.json" \
            "${HOME}/.claude/skills" "$scratch" || status=1
        set_claude_beads_actor "${HOME}/.claude/settings.json" || status=1
    fi
    if tool_installed codex; then
        tools_log "Hooking Beads into Codex"
        { mkdir -p -- "$(codex_dir)" \
            && add_beads_hooks "$(codex_dir)/hooks.json" "${scratch}/.codex/hooks.json"; } || status=1
        set_codex_beads_actor || status=1
    fi
    if tool_installed codex || tool_installed opencode || tool_installed pi; then
        tools_log "Installing Beads skill in ~/.agents/skills for Codex, OpenCode and Pi"
        install_beads_skill "${HOME}/.agents/skills" "$scratch" || status=1
    fi
    remove_old_beads_skills || status=1
    return "$status"
}

install_selected_tools() {
    local tool outcome
    for tool in "${TOOLS_SELECTED[@]}"; do
        if tool_installed "$tool" && ((TOOLS_UPDATE == 0)); then
            tools_log "${tool} is already installed; --update updates it"
            TOOLS_RESULTS+=("${tool}: already installed")
        else
            outcome=installed
            if tool_installed "$tool"; then
                outcome=updated
            fi
            tools_log "${tool}: running its installer"
            if "install_${tool//-/_}" && hash -r && tool_installed "$tool"; then
                TOOLS_RESULTS+=("${tool}: ${outcome}")
            else
                tools_warn "${tool} was not ${outcome}; see the installer's output above."
                TOOLS_RESULTS+=("${tool}: FAILED")
                TOOLS_FAILED+=("$tool")
                continue
            fi
        fi
        if [[ $tool == codex ]]; then
            if write_codex_rules; then
                TOOLS_RESULTS+=("codex rules: in place")
            else
                TOOLS_RESULTS+=("codex rules: FAILED")
                TOOLS_FAILED+=("codex rules")
            fi
        fi
        if [[ $tool == beads ]]; then
            if hook_beads; then
                TOOLS_RESULTS+=("beads hooks: in place for the installed agents")
            else
                TOOLS_RESULTS+=("beads hooks: FAILED")
                TOOLS_FAILED+=("beads hooks")
            fi
        fi
    done
}

# ---------------------------------------------------------
# Output
# ---------------------------------------------------------

print_tools_status() {
    local tool command
    for tool in "${AGENT_TOOLS[@]}"; do
        command=$(tool_command "$tool")
        if ! tool_installed "$tool"; then
            printf '  %-13s not installed\n' "$tool"
        elif [[ -z $command ]]; then
            printf '  %-13s registered with the installed agents\n' "$tool"
        else
            printf '  %-13s %s\n' "$tool" "$(command -v "$command")"
        fi
    done
}

print_tools_summary() {
    echo
    echo "Summary"
    printf '  %s\n' "${TOOLS_RESULTS[@]}"
    if ((LOCAL_BIN_ON_PATH == 0)); then
        echo "  PATH:   ~/.local/bin is not on this shell's PATH yet. Open a new terminal,"
        echo "          or run: export PATH=\"\$HOME/.local/bin:\$PATH\""
    fi
    if tool_installed mise && ! command -v node >/dev/null 2>&1; then
        echo "  mise:   open a new terminal to get mise's Node on PATH."
    fi
    if tool_installed claude || tool_installed codex || tool_installed opencode || tool_installed pi; then
        echo "  Login:  once, if not done yet: run claude, codex login --device-auth,"
        echo "          opencode (then /connect), and pi (then /login to pick a provider)."
    fi
    # Codex runs a hook only once it is trusted, and asks again when one changes.
    if tool_installed codex && tool_installed beads; then
        echo "  Hooks:  start codex and trust the hooks added here when it shows Hooks need"
        echo "          review. Codex runs no hook you haven't trusted."
    fi
    if ((CONTEXT7_KEYLESS == 1)); then
        echo "  Key:    context7 runs without an API key, at low rate limits. To add a free key"
        echo "          from context7.com/dashboard: install-agent-tools --only context7 --update"
    fi
    if ((${#TOOLS_FAILED[@]} > 0)); then
        echo "  Failed: ${TOOLS_FAILED[*]}. Run install-agent-tools again to retry."
    fi
}

tools_main() {
    set -Eeuo pipefail
    shopt -s inherit_errexit
    trap 'tools_on_error "$LINENO" "$BASH_COMMAND"' ERR
    trap tools_cleanup EXIT
    umask 022

    parse_tools_args "$@"
    use_local_bin
    if ((TOOLS_LIST_ONLY == 1)); then
        print_tools_status
        return 0
    fi
    check_tools_account
    tools_prepare_work_dir
    install_selected_tools
    print_tools_summary
    if ((${#TOOLS_FAILED[@]} > 0)); then
        exit 1
    fi
}

if [[ ${AGENT_TOOLS_SOURCE_ONLY:-} != 1 ]]; then
    tools_main "$@"
fi
