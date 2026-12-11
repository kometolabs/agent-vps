#!/usr/bin/env bash

#
# Installs the coding agent tools for the agent account: Claude Code, Codex,
# rtk and herdr-core (hc). Each comes from its vendor's official installer and
# lands in ~/.local/bin, without sudo. Optional: the tools can also be
# installed by hand, as the README shows.
#
# Usage: install-agent-tools [--only claude,codex,rtk,herdr] [--update]
#    or: install-agent-tools --list
#
# Run it as the agent account, for example in a herdr terminal, never as root
# or an administrator: the installers run with the account's access, and so do
# the agents they install. Tools already installed are skipped; --update runs
# their installers again. Selecting rtk also hooks it into Claude Code and
# Codex, when they are installed. Logging in to Claude Code and Codex stays
# manual (see the README).
#
# setup-agent-server.sh copies this script to /usr/local/bin/install-agent-tools.
# It also runs on its own: bash install-agent-tools.sh
#
# Adding a tool: append its name to AGENT_TOOLS, give its command in
# tool_command and write an install_<name> function.
#
# Everything below is defined in functions and tools_main runs on the last
# line, so a truncated download runs nothing.
#

# Agents come before rtk, which hooks into them.
readonly -a AGENT_TOOLS=(claude codex rtk herdr)
readonly CLAUDE_INSTALLER_URL="https://claude.ai/install.sh"
readonly CODEX_INSTALLER_URL="https://chatgpt.com/codex/install.sh"
readonly RTK_INSTALLER_URL="https://raw.githubusercontent.com/rtk-ai/rtk/refs/heads/master/install.sh"
readonly HERDR_INSTALLER_URL="https://releases.herdr.dev/core/install.sh"

TOOLS_WORK_DIR=""
TOOLS_UPDATE=0
TOOLS_LIST_ONLY=0
TOOLS_SELECTED=()
TOOLS_RESULTS=()
TOOLS_FAILED=()
LOCAL_BIN_ON_PATH=1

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

# Prints the command a tool installs; fails for an unknown tool.
tool_command() {
    case $1 in
        claude) echo claude ;;
        codex) echo codex ;;
        rtk) echo rtk ;;
        herdr) echo hc ;;
        *) return 1 ;;
    esac
}

tool_installed() {
    local command
    command=$(tool_command "$1") || return 1
    command -v "$command" >/dev/null 2>&1
}

# Prints the tools named in $1, a comma-separated list, one per line and in
# AGENT_TOOLS order, so rtk comes after the agents it hooks into. Fails on an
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
    local tool=$1 url=$2 shell=$3 file
    shift 3
    file="${TOOLS_WORK_DIR}/${tool}-install.sh"
    if ! tools_download "$url" "$file"; then
        tools_warn "Could not download the ${tool} installer from ${url}."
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

install_rtk() { run_installer rtk "$RTK_INSTALLER_URL" sh; }

# On an update, the installer swaps hc the planned way, so herdr's terminals
# and the agents in them keep running.
install_herdr() { run_installer herdr "$HERDR_INSTALLER_URL" sh; }

# Hooks rtk into the agents that are installed, so their shell commands run
# through it. rtk init leaves a hook that is already registered in place.
# rtk's telemetry is off unless opted in, but rtk init asks about it once;
# recording "no" first keeps the run unattended (`rtk telemetry enable` opts in
# later). With stdin from /dev/null, any other question rtk adds takes its
# default instead of waiting.
hook_rtk() {
    local status=0
    rtk telemetry disable </dev/null >/dev/null || tools_warn "Could not record rtk's telemetry choice; rtk init may ask."
    if tool_installed claude; then
        tools_log "Hooking rtk into Claude Code"
        rtk init -g --auto-patch </dev/null || status=1
    fi
    if tool_installed codex; then
        tools_log "Hooking rtk into Codex"
        rtk init -g --codex </dev/null || status=1
    fi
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
            if "install_${tool}" && hash -r && tool_installed "$tool"; then
                TOOLS_RESULTS+=("${tool}: ${outcome}")
            else
                tools_warn "${tool} was not ${outcome}; see the installer's output above."
                TOOLS_RESULTS+=("${tool}: FAILED")
                TOOLS_FAILED+=("$tool")
                continue
            fi
        fi
        if [[ $tool == rtk ]]; then
            if hook_rtk; then
                TOOLS_RESULTS+=("rtk hooks: in place for the installed agents")
            else
                TOOLS_RESULTS+=("rtk hooks: FAILED")
                TOOLS_FAILED+=("rtk hooks")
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
        if tool_installed "$tool"; then
            printf '  %-7s %s\n' "$tool" "$(command -v "$command")"
        else
            printf '  %-7s not installed\n' "$tool"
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
    if tool_installed claude || tool_installed codex; then
        echo "  Login:  once, if not done yet: run claude, and codex login --device-auth."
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
    TOOLS_WORK_DIR=$(mktemp -d)
    install_selected_tools
    print_tools_summary
    if ((${#TOOLS_FAILED[@]} > 0)); then
        exit 1
    fi
}

if [[ ${AGENT_TOOLS_SOURCE_ONLY:-} != 1 ]]; then
    tools_main "$@"
fi
