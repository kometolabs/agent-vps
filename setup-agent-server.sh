#!/usr/bin/env bash

#
# Prepares a fresh Ubuntu server for coding agents managed by herdr: runs
# harden.sh unchanged, then adds an unprivileged 'agent' account with resource
# limits and rootless Docker, installs Google Chrome for agent-browser and the
# GitHub CLI, closes the public HTTP/HTTPS openings, and joins the server to a
# tailnet with Tailscale SSH. It also copies install-agent-tools.sh to /usr/local/bin, for
# the agent to install Claude Code, Codex, OpenCode, Pi and its other tools
# later, and the files in agent-home/ to the agent's home, with ~/AGENTS.md
# wired into Claude Code, Codex, OpenCode and Pi.
#
# Usage: ./setup-agent-server.sh
#    or: GITHUB_USERNAME=your_username SSH_PORT=20202 TS_AUTHKEY=tskey-auth-... ./setup-agent-server.sh
#
# Run it as root, once, on a fresh Ubuntu 26.04 server, from a checkout or
# release archive: harden.sh must sit next to this script, and so should
# install-agent-tools.sh and agent-home/. It prompts for
# GITHUB_USERNAME, SSH_PORT and TS_AUTHKEY when they are not set. The auth key
# must be a one-time key tagged for the server (for example tag:agent-server);
# an untagged server is logged out again and the script stops.
#
# Optional: TS_HOSTNAME (the server's hostname and MagicDNS name, default
# agent-vps), AGENT_MEMORY_MAX (default 85%),
# AGENT_CPU_QUOTA (default 90% of all cores, e.g. 360% on 4 cores) and
# AGENT_TASKS_MAX (default 8192) for the agent's user slice.
#
# Everything below is defined in functions and agent_main runs on the last
# line, so a truncated download runs nothing.
#

readonly AGENT_USER="agent"
readonly AGENT_HOME="/home/${AGENT_USER}"
readonly AGENT_DEFAULT_MEMORY_MAX="85%"
readonly AGENT_DEFAULT_TASKS_MAX="8192"
readonly AGENT_MANAGED_HEADER="# Managed by setup-agent-server.sh (agent-vps)."
readonly DEFAULT_SERVER_NAME="agent-vps"
readonly HOSTS_FILE="/etc/hosts"
readonly CLOUD_CFG_DIR="/etc/cloud/cloud.cfg.d"
readonly CLOUD_NAME_CFG="${CLOUD_CFG_DIR}/99-agent-vps-hostname.cfg"
readonly TAILSCALE_REPO="https://pkgs.tailscale.com/stable/ubuntu"
readonly TAILSCALE_KEYRING="/usr/share/keyrings/tailscale-archive-keyring.gpg"
readonly TAILSCALE_SOURCES="/etc/apt/sources.list.d/tailscale.list"
readonly CGROUP_ROOT="/sys/fs/cgroup"
readonly SUBID_DEFAULT_START=100000
readonly SUBID_COUNT=65536
readonly AGENT_TOOLS_BIN="/usr/local/bin/install-agent-tools"
readonly CHROME_KEY_URL="https://dl.google.com/linux/linux_signing_key.pub"
readonly CHROME_REPO="https://dl.google.com/linux/chrome-stable/deb/"
# The package replaces this file with its own on install, and the key below
# with /usr/share/keyrings/google-chrome.gpg.
readonly CHROME_SOURCES="/etc/apt/sources.list.d/google-chrome.sources"
readonly CHROME_BOOTSTRAP_KEY="/etc/apt/keyrings/agent-vps-google-chrome.asc"
readonly CHROME_BIN="/usr/bin/google-chrome-stable"
readonly GH_KEYRING_URL="https://cli.github.com/packages/githubcli-archive-keyring.gpg"
# The SHA-256 that GitHub's Linux install guide (docs/install_linux.md in
# cli/cli) publishes for that keyring. When GitHub replaces the keyring, the
# GitHub CLI is skipped with a warning until this is updated.
readonly GH_KEYRING_SHA256="6084d5d7bd8e288441e0e94fc6275570895da18e6751f70f057485dc2d1a811b"
readonly GH_REPO="https://cli.github.com/packages"
# The paths GitHub's install guide uses, so following it later changes the
# same files instead of adding a second copy of the repository.
readonly GH_KEYRING="/etc/apt/keyrings/githubcli-archive-keyring.gpg"
readonly GH_SOURCES="/etc/apt/sources.list.d/github-cli.list"
readonly GH_BIN="/usr/bin/gh"
# Folder next to this script whose files are copied to the agent's home.
readonly AGENT_HOME_SRC="agent-home"
readonly AGENT_NOTES="AGENTS.md"

HARDEN_SCRIPT=""
AGENT_TOOLS_INSTALLED=0
AGENT_NOTES_INSTALLED=0
CHROME_ARCH=""
CHROME_STATUS="not installed"
GH_KEY_READY=0
GH_STATUS="not installed"
TS_AUTHKEY_FILE=""
TAILNET_TAGS=""
TAILNET_NAME=""
PROVIDER_HOSTNAME=""

# ---------------------------------------------------------
# Loading harden.sh
# ---------------------------------------------------------

# Loads harden.sh's functions and settings without running it. It defines
# log, die, write_managed_file and the other helpers used below, so no
# function in this file may share a name with one in harden.sh.
load_harden() {
    local dir
    dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd) || return 1
    HARDEN_SCRIPT="${dir}/harden.sh"
    if [[ ! -f $HARDEN_SCRIPT ]]; then
        printf 'Error: harden.sh not found next to setup-agent-server.sh (%s). Run it from a checkout or release archive.\n' "$dir" >&2
        exit 1
    fi
    # shellcheck source=harden.sh
    HARDEN_SOURCE_ONLY=1 source "$HARDEN_SCRIPT"
}

# ---------------------------------------------------------
# Input validation
# ---------------------------------------------------------

validate_ts_authkey() { [[ $1 =~ ^tskey-auth-[A-Za-z0-9-]{8,}$ ]]; }

validate_ts_hostname() { [[ $1 =~ ^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?$ ]]; }

# Prints the server's name: $1 in lowercase, as MagicDNS shows it, or the
# neutral default when $1 is empty.
agent_server_name() {
    local name=${1:-$DEFAULT_SERVER_NAME}
    printf '%s' "${name,,}"
}

# systemd MemoryMax: a share of physical memory, bytes with an optional
# K/M/G/T suffix, or infinity.
validate_memory_max() { [[ $1 =~ ^(([1-9][0-9]?|100)%|[1-9][0-9]*[KMGT]?|infinity)$ ]]; }

# systemd CPUQuota: a percentage of one CPU, so 200% is two full cores.
validate_cpu_quota() { [[ $1 =~ ^[1-9][0-9]*%$ ]]; }

validate_tasks_max() { [[ $1 =~ ^([1-9][0-9]*|infinity)$ ]]; }

# Tailscale SSH takes port 22 on the Tailscale address, so sshd on 22 would be
# unreachable over the tailnet, where app logs in once public SSH is closed.
validate_agent_ssh_port() { [[ $1 != 22 ]]; }

default_cpu_quota() { printf '%s%%' "$(($(nproc) * 90))"; }

# ---------------------------------------------------------
# Checks that run before anything changes
# ---------------------------------------------------------

check_agent_fresh() {
    if getent passwd "$AGENT_USER" >/dev/null; then
        die "User '${AGENT_USER}' already exists. This script runs once, on a fresh server."
    fi
    if [[ -e $AGENT_HOME ]]; then
        die "${AGENT_HOME} already exists. This script runs once, on a fresh server."
    fi
}

# Reads the auth key into a private file and drops it from the environment,
# so it never reaches harden.sh, logs, the process list or shell history.
resolve_agent_inputs() {
    validate_agent_ssh_port "$SSH_PORT" \
        || die "SSH port 22 is taken by Tailscale SSH on the tailnet. Choose another port (default ${DEFAULT_SSH_PORT})."
    if [[ -z ${TS_AUTHKEY:-} ]]; then
        has_tty || die "TS_AUTHKEY is not set and there is no terminal to ask for it."
        read -rsp "Tailscale auth key (input hidden): " TS_AUTHKEY </dev/tty
        echo >/dev/tty
    fi
    validate_ts_authkey "$TS_AUTHKEY" \
        || die "TS_AUTHKEY does not look like a Tailscale auth key (tskey-auth-...). Create a one-time, tagged key in the Tailscale admin console."
    TS_AUTHKEY_FILE="${WORK_DIR}/ts-authkey"
    (umask 077 && printf '%s' "$TS_AUTHKEY" >"$TS_AUTHKEY_FILE")
    unset TS_AUTHKEY

    validate_ts_hostname "${TS_HOSTNAME:-$DEFAULT_SERVER_NAME}" \
        || die "Invalid TS_HOSTNAME '${TS_HOSTNAME:-}'. Use letters, digits and hyphens, at most 63 characters."
    TS_HOSTNAME=$(agent_server_name "${TS_HOSTNAME:-}")

    AGENT_MEMORY_MAX=${AGENT_MEMORY_MAX:-$AGENT_DEFAULT_MEMORY_MAX}
    AGENT_CPU_QUOTA=${AGENT_CPU_QUOTA:-$(default_cpu_quota)}
    AGENT_TASKS_MAX=${AGENT_TASKS_MAX:-$AGENT_DEFAULT_TASKS_MAX}
    validate_memory_max "$AGENT_MEMORY_MAX" \
        || die "Invalid AGENT_MEMORY_MAX '${AGENT_MEMORY_MAX}'. Use a percentage such as 85%, bytes such as 6G, or infinity."
    validate_cpu_quota "$AGENT_CPU_QUOTA" \
        || die "Invalid AGENT_CPU_QUOTA '${AGENT_CPU_QUOTA}'. Use a percentage of one CPU, such as 180%."
    validate_tasks_max "$AGENT_TASKS_MAX" \
        || die "Invalid AGENT_TASKS_MAX '${AGENT_TASKS_MAX}'. Use a positive number or infinity."
}

# Succeeds when $1 starts like a binary OpenPGP public key packet, the format
# of Tailscale's .noarmor.gpg keyrings.
is_openpgp_binary_key() {
    local first
    first=$(od -An -tx1 -N1 "$1" | tr -d ' \n')
    [[ $first == 98 || $first == 99 || $first == 9a || $first == c6 ]]
}

# Prints apt source files that point at Tailscale's repository.
find_tailscale_sources() {
    local file
    for file in /etc/apt/sources.list /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources; do
        if [[ -f $file ]] && grep -Eq '^[^#]*pkgs\.tailscale\.com' "$file"; then
            printf '%s\n' "$file"
        fi
    done
}

# Downloads Tailscale's signing key before anything changes, so a network or
# repository problem stops the run while the server is still untouched.
prefetch_tailscale_key() {
    local codename
    codename=$(os_codename)
    log "Downloading Tailscale's signing key"
    download "${TAILSCALE_REPO}/${codename}.noarmor.gpg" "${WORK_DIR}/tailscale.gpg" \
        || die "Could not download Tailscale's signing key for Ubuntu ${codename}. Stopping before any change."
    is_openpgp_binary_key "${WORK_DIR}/tailscale.gpg" \
        || die "Tailscale's signing key download is not an OpenPGP key. Stopping before any change."
}

# Google publishes Chrome for Linux on amd64 and arm64 only.
chrome_supported_arch() { [[ $1 == amd64 || $1 == arm64 ]]; }

# Downloads Google's signing key for Chrome before anything changes. On other
# architectures Chrome is skipped and agent-browser has no browser.
prefetch_chrome_key() {
    local arch
    arch=$(dpkg --print-architecture)
    if ! chrome_supported_arch "$arch"; then
        warn "Google Chrome is not published for ${arch}; agent-browser will have no browser."
        return 0
    fi
    log "Downloading Google's signing key for Chrome"
    download "$CHROME_KEY_URL" "${WORK_DIR}/google-chrome.asc" \
        || die "Could not download Google's signing key for Chrome. Stopping before any change."
    grep -q 'BEGIN PGP PUBLIC KEY BLOCK' "${WORK_DIR}/google-chrome.asc" \
        || die "Google's signing key download is not a PGP public key. Stopping before any change."
    CHROME_ARCH=$arch
}

# Succeeds when the file $1 has the SHA-256 $2.
file_has_sha256() { [[ $(sha256sum <"$1" | cut -d' ' -f1) == "$2" ]]; }

# Downloads the keyring that signs GitHub CLI packages before anything
# changes, and checks it against the hash GitHub publishes. The GitHub CLI is
# optional for the server, so a failure skips it with a warning.
prefetch_gh_key() {
    log "Downloading GitHub's signing key for the GitHub CLI"
    if ! download "$GH_KEYRING_URL" "${WORK_DIR}/githubcli.gpg"; then
        warn "Could not download GitHub's signing key; the GitHub CLI will not be installed. The README shows how to install it later."
        return 0
    fi
    if ! file_has_sha256 "${WORK_DIR}/githubcli.gpg" "$GH_KEYRING_SHA256"; then
        warn "GitHub's signing key does not have the SHA-256 GitHub publishes for it; the GitHub CLI will not be installed. The README shows how to install it later."
        return 0
    fi
    GH_KEY_READY=1
}

# ---------------------------------------------------------
# Step 1: Run harden.sh
# ---------------------------------------------------------

run_harden() {
    log "Running harden.sh"
    GITHUB_USERNAME=$GITHUB_USERNAME SSH_PORT=$SSH_PORT bash "$HARDEN_SCRIPT" \
        || die "harden.sh failed; see its output above. Start again on a fresh server."
    log "harden.sh finished; applying the agent layer. Its summary above is superseded by the one at the end."
}

# ---------------------------------------------------------
# Step 2: Name the server
# ---------------------------------------------------------

# Reads a hosts file on stdin and prints it with the server's 127.0.1.1 line
# naming $1: the first such line is replaced, others are dropped, and one is
# added when there is none.
render_etc_hosts() {
    awk -v name="$1" '
        $1 == "127.0.1.1" { if (!done) print "127.0.1.1 " name; done = 1; next }
        { print }
        END { if (!done) print "127.0.1.1 " name }
    '
}

# cloud-init settings that keep the name across reboots: preserve_hostname
# stops cloud-init from setting the hostname, and hostname and fqdn replace the
# provider's name when cloud-init rewrites /etc/hosts on boot (manage_etc_hosts,
# which some providers turn on). The provider's vendor-data and the server's
# user-data still take precedence over this directory.
render_cloud_name() {
    printf '%s\n' "$AGENT_MANAGED_HEADER" \
        "# Keeps the server's name; cloud-init would otherwise restore the provider's name." \
        "preserve_hostname: true" \
        "hostname: $1" \
        "fqdn: $1"
}

# Providers name servers after their plan and data center (for example
# ubuntu-4gb-hel1-5). Tailscale names the machine after the OS hostname and
# keeps the OS hostname in the machine's details, and a certificate from
# `tailscale serve` publishes the machine name in public Certificate
# Transparency logs. So the server gets a neutral name before Tailscale first
# starts.
set_server_name() {
    local hosts_src=$HOSTS_FILE
    PROVIDER_HOSTNAME=$(uname -n)
    log "Naming the server ${TS_HOSTNAME}"
    hostnamectl set-hostname "$TS_HOSTNAME"
    [[ -f $hosts_src ]] || hosts_src=/dev/null
    write_managed_file "$HOSTS_FILE" 0644 root:root < <(render_etc_hosts "$TS_HOSTNAME" <"$hosts_src")
    if [[ -d $CLOUD_CFG_DIR ]]; then
        write_managed_file "$CLOUD_NAME_CFG" 0644 root:root < <(render_cloud_name "$TS_HOSTNAME")
    fi
    [[ $(uname -n) == "$TS_HOSTNAME" ]] \
        || die "The hostname is '$(uname -n)' after renaming, not '${TS_HOSTNAME}'."
}

# ---------------------------------------------------------
# Step 3: Join the tailnet with Tailscale SSH
# ---------------------------------------------------------

install_tailscale() {
    local codename sources candidate
    codename=$(os_codename)
    log "Installing Tailscale"
    sources=$(find_tailscale_sources)
    if [[ -n $sources ]]; then
        warn "Using the Tailscale apt repository already configured in: ${sources//$'\n'/, }"
    else
        write_managed_file "$TAILSCALE_KEYRING" 0644 root:root <"${WORK_DIR}/tailscale.gpg"
        write_managed_file "$TAILSCALE_SOURCES" 0644 root:root <<EOF
${AGENT_MANAGED_HEADER}
deb [signed-by=${TAILSCALE_KEYRING}] ${TAILSCALE_REPO} ${codename} main
EOF
    fi
    apt_get update
    candidate=$(apt-cache policy tailscale | awk '/Candidate:/ { print $2 }')
    [[ -n $candidate && $candidate != "(none)" ]] \
        || die "Tailscale packages are not available for Ubuntu ${codename}."
    apt_get install tailscale
    systemctl enable --quiet --now tailscaled
}

# Reads `tailscale status --json` on stdin and prints the local node's tags,
# space-separated, or nothing when it has none.
tailnet_tags() { jq -r '(.Self.Tags // []) | join(" ")'; }

tailnet_state() { jq -r '.BackendState // ""'; }

tailnet_dns_name() { jq -r '(.Self.DNSName // "") | rtrimstr(".")'; }

join_tailnet() {
    local status tags state
    local -a args=(up "--auth-key=file:${TS_AUTHKEY_FILE}" --ssh --timeout=120s "--hostname=${TS_HOSTNAME}")
    log "Joining the tailnet with Tailscale SSH"
    if ! tailscale "${args[@]}"; then
        rm -f "$TS_AUTHKEY_FILE"
        die "Could not join the tailnet. Check that the auth key is valid, unused and not expired, then start again on a fresh server."
    fi
    rm -f "$TS_AUTHKEY_FILE"
    status=$(tailscale status --json)
    state=$(tailnet_state <<<"$status")
    [[ $state == Running ]] || die "Tailscale is not running after joining (state '${state}')."
    tags=$(tailnet_tags <<<"$status")
    if [[ -z $tags ]]; then
        # Untagged, the server belongs to the key's owner, and Tailscale's
        # default SSH rule would let that owner log in as root or app.
        tailscale logout || true
        die "The server joined without a tag, so it was logged out again. Create a one-time auth key with a tag (for example tag:agent-server) and start again on a fresh server."
    fi
    TAILNET_TAGS=$tags
    TAILNET_NAME=$(tailnet_dns_name <<<"$status")
}

# ---------------------------------------------------------
# Step 4: Create the agent account
# ---------------------------------------------------------

# Prints the first subordinate ID after every range in $1 (an /etc/subuid or
# /etc/subgid file), or the default start when it has none.
next_subid_start() {
    awk -F: -v start="$SUBID_DEFAULT_START" '
        NF == 3 && $2 ~ /^[0-9]+$/ && $3 ~ /^[0-9]+$/ && $2 + $3 > start { start = $2 + $3 }
        END { print start }
    ' "$1"
}

# Prints the size of the user's largest range in $2, or 0.
subid_count() {
    awk -F: -v user="$1" '$1 == user && $3 > max { max = $3 } END { print max + 0 }' "$2"
}

# useradd allocates subordinate IDs for rootless containers by default on
# Ubuntu; add a range only if it did not.
ensure_subids() {
    local file start flag
    for file in /etc/subuid /etc/subgid; do
        [[ -f $file ]] || touch "$file"
        if (($(subid_count "$AGENT_USER" "$file") < SUBID_COUNT)); then
            start=$(next_subid_start "$file")
            flag=--add-subuids
            if [[ $file == /etc/subgid ]]; then
                flag=--add-subgids
            fi
            usermod "$flag" "${start}-$((start + SUBID_COUNT - 1))" "$AGENT_USER"
        fi
        (($(subid_count "$AGENT_USER" "$file") >= SUBID_COUNT)) \
            || die "${AGENT_USER} has fewer than ${SUBID_COUNT} subordinate IDs in ${file}."
    done
}

create_agent_user() {
    log "Creating user '${AGENT_USER}' (no sudo, no Docker group, no SSH keys)"
    useradd --create-home --home-dir "$AGENT_HOME" --shell /bin/bash --user-group --password '*' "$AGENT_USER"
    [[ -d $AGENT_HOME && ! -L $AGENT_HOME ]] || die "${AGENT_HOME} is missing or is a symlink."
    chmod 0700 "$AGENT_HOME"
    ensure_subids
}

# Agents must not read app's keys or files. Ubuntu creates homes as 0750 with
# a private group, so this only guards against a changed HOME_MODE.
close_app_home() {
    chmod o-rwx "$APP_HOME"
}

# ---------------------------------------------------------
# Step 5: Limit the agent's resources
# ---------------------------------------------------------

render_slice_limits() {
    printf '%s\n' "$AGENT_MANAGED_HEADER" \
        "# Limits for everything ${AGENT_USER} runs: herdr, agents, dev servers and rootless containers." \
        "[Slice]" \
        "MemoryMax=$1" \
        "CPUQuota=$2" \
        "TasksMax=$3"
}

render_user_delegate() {
    printf '%s\n' "$AGENT_MANAGED_HEADER" \
        "# Lets rootless Docker apply per-container CPU, memory, I/O and process limits." \
        "[Service]" \
        "Delegate=cpu cpuset io memory pids"
}

configure_agent_slice() {
    local uid slice_dir service_dir
    uid=$(id -u "$AGENT_USER")
    slice_dir="/etc/systemd/system/user-${uid}.slice.d"
    service_dir="/etc/systemd/system/user@${uid}.service.d"
    log "Limiting ${AGENT_USER}: MemoryMax=${AGENT_MEMORY_MAX} CPUQuota=${AGENT_CPU_QUOTA} TasksMax=${AGENT_TASKS_MAX}"
    install -d -m 0755 "$slice_dir" "$service_dir"
    write_managed_file "${slice_dir}/50-agent-limits.conf" 0644 root:root \
        < <(render_slice_limits "$AGENT_MEMORY_MAX" "$AGENT_CPU_QUOTA" "$AGENT_TASKS_MAX")
    write_managed_file "${service_dir}/50-agent-delegate.conf" 0644 root:root < <(render_user_delegate)
    systemctl daemon-reload
}

# Reads the cgroup files in $1 (the agent's slice) and prints one line for
# every limit that is not in force. $2 and $3 are the configured MemoryMax and
# TasksMax.
check_slice_files() {
    local dir=$1 memory=$2 tasks=$3 value
    value=$(cat "${dir}/memory.max" 2>/dev/null) || value=missing
    if [[ $memory == infinity && $value != max ]] || [[ $memory != infinity && ! $value =~ ^[0-9]+$ ]]; then
        echo "memory.max is '${value}'"
    fi
    value=$(cat "${dir}/pids.max" 2>/dev/null) || value=missing
    if [[ $tasks == infinity && $value != max ]] || [[ $tasks != infinity && $value != "$tasks" ]]; then
        echo "pids.max is '${value}', expected '${tasks}'"
    fi
    value=$(cat "${dir}/cpu.max" 2>/dev/null) || value=missing
    if [[ ! $value =~ ^[0-9]+\ [0-9]+$ ]]; then
        echo "cpu.max is '${value}'"
    fi
}

# Prints the controllers from $1 that the cgroup file $2 does not list.
missing_controllers() {
    local controller
    local -a available=()
    read -ra available <"$2" || true
    for controller in $1; do
        if [[ " ${available[*]} " != *" ${controller} "* ]]; then
            printf '%s ' "$controller"
        fi
    done
}

# ---------------------------------------------------------
# Step 6: Docker: rootful daemon off, rootless Docker for the agent
# ---------------------------------------------------------

disable_rootful_docker() {
    local unit
    log "Disabling the rootful Docker daemon and containerd"
    systemctl disable --quiet --now docker.socket docker.service containerd.service
    for unit in docker.socket docker.service containerd.service; do
        if systemctl is-active --quiet "$unit"; then
            die "${unit} is still running."
        fi
    done
}

install_rootless_prereqs() {
    log "Installing rootless Docker prerequisites"
    apt_get install uidmap dbus-user-session slirp4netns docker-ce-rootless-extras
    if [[ $(sysctl -n kernel.apparmor_restrict_unprivileged_userns 2>/dev/null) == 1 ]] \
        && ! grep -rqs '/usr/bin/rootlesskit' /etc/apparmor.d/; then
        die "AppArmor blocks user namespaces and has no profile for /usr/bin/rootlesskit, so rootless Docker cannot start."
    fi
}

# Runs a command as the agent inside its home, with the environment of its
# systemd user manager, which lingering keeps running.
as_agent() {
    local uid
    uid=$(id -u "$AGENT_USER")
    (
        cd "$AGENT_HOME" \
            && runuser -u "$AGENT_USER" -- env HOME="$AGENT_HOME" USER="$AGENT_USER" LOGNAME="$AGENT_USER" \
                XDG_RUNTIME_DIR="/run/user/${uid}" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/${uid}/bus" \
                PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin "$@"
    )
}

enable_agent_linger() {
    local uid slice problems missing
    uid=$(id -u "$AGENT_USER")
    slice="${CGROUP_ROOT}/user.slice/user-${uid}.slice"
    log "Enabling lingering for ${AGENT_USER}"
    loginctl enable-linger "$AGENT_USER"
    for _ in $(seq 1 30); do
        if systemctl is-active --quiet "user@${uid}.service" && [[ -S /run/user/${uid}/bus ]]; then
            break
        fi
        sleep 1
    done
    systemctl is-active --quiet "user@${uid}.service" || die "The systemd user manager for ${AGENT_USER} did not start."
    [[ -S /run/user/${uid}/bus ]] || die "The D-Bus session bus for ${AGENT_USER} did not start."

    problems=$(check_slice_files "$slice" "$AGENT_MEMORY_MAX" "$AGENT_TASKS_MAX")
    [[ -z $problems ]] || die "The ${AGENT_USER} slice limits are not in force:"$'\n'"${problems}"
    missing=$(missing_controllers "cpu io memory pids" "${slice}/user@${uid}.service/cgroup.controllers" 2>/dev/null) \
        || missing="cpu io memory pids"
    if [[ -n $missing ]]; then
        warn "Controllers not delegated to ${AGENT_USER}'s user manager: ${missing}; per-container limits for them will be ignored."
    fi
}

setup_rootless_docker() {
    log "Setting up rootless Docker for ${AGENT_USER}"
    as_agent dockerd-rootless-setuptool.sh install \
        || die "dockerd-rootless-setuptool.sh failed for ${AGENT_USER}; see its output above."
    as_agent docker info --format '{{json .SecurityOptions}}' | grep -q 'name=rootless' \
        || die "Docker for ${AGENT_USER} is not running in rootless mode."
}

# ---------------------------------------------------------
# Step 7: Google Chrome for agent-browser
# ---------------------------------------------------------

render_chrome_sources() {
    printf '%s\n' "$AGENT_MANAGED_HEADER" \
        "# Installing google-chrome-stable replaces this file with the package's own." \
        "Types: deb" \
        "URIs: ${CHROME_REPO}" \
        "Suites: stable" \
        "Components: main" \
        "Architectures: $1" \
        "Signed-By: ${CHROME_BOOTSTRAP_KEY}"
}

# agent-browser drives this system Chrome. The Chrome it downloads itself has
# no AppArmor profile, so Ubuntu blocks the user namespaces its sandbox needs;
# Ubuntu's AppArmor covers /opt/google/chrome. The package's dependencies bring
# the libraries a browser needs on a server without a desktop, and its install
# script replaces the repository file and key written here with its own, which
# keep Chrome updated through apt. Chrome is optional for the server, so a
# failure here is a warning.
install_chrome() {
    [[ -n $CHROME_ARCH ]] || return 0
    log "Installing Google Chrome for agent-browser"
    install -d -m 0755 /etc/apt/keyrings
    write_managed_file "$CHROME_BOOTSTRAP_KEY" 0644 root:root <"${WORK_DIR}/google-chrome.asc"
    write_managed_file "$CHROME_SOURCES" 0644 root:root < <(render_chrome_sources "$CHROME_ARCH")
    if apt_get update && apt_get install google-chrome-stable && [[ -x $CHROME_BIN ]]; then
        CHROME_STATUS="installed"
    else
        warn "Google Chrome could not be installed; agent-browser will have no browser. The README shows how to install it later."
    fi
    # Once the package has written its own repository file, the bootstrap key
    # is unused. Without the package, both go, so apt keeps working.
    if [[ $CHROME_STATUS != installed ]] && grep -qF "$CHROME_BOOTSTRAP_KEY" "$CHROME_SOURCES" 2>/dev/null; then
        rm -f "$CHROME_SOURCES"
    fi
    if ! grep -qF "$CHROME_BOOTSTRAP_KEY" "$CHROME_SOURCES" 2>/dev/null; then
        rm -f "$CHROME_BOOTSTRAP_KEY"
    fi
}

# Starts Chrome headless as the agent, as agent-browser does, so a sandbox that
# AppArmor blocks shows up now rather than in an agent's first session.
check_chrome_as_agent() {
    [[ $CHROME_STATUS == installed ]] || return 0
    log "Starting Google Chrome headless as ${AGENT_USER}"
    # shellcheck disable=SC2016 # expanded by the agent's shell
    if as_agent bash -c 'dir=$(mktemp -d) || exit 1
        timeout 60 "$1" --headless --no-first-run --user-data-dir="$dir" --dump-dom about:blank >/dev/null 2>&1
        status=$?
        rm -rf "$dir"
        exit "$status"' _ "$CHROME_BIN"; then
        CHROME_STATUS="installed; starts headless as ${AGENT_USER}"
    else
        warn "Google Chrome does not start headless as ${AGENT_USER}; agent-browser may fail with 'No usable sandbox!'. See the README."
        CHROME_STATUS="installed, but did not start headless as ${AGENT_USER}"
    fi
}

# ---------------------------------------------------------
# Step 8: The GitHub CLI
# ---------------------------------------------------------

render_gh_sources() {
    printf '%s\n' "$AGENT_MANAGED_HEADER" \
        "deb [arch=$1 signed-by=${GH_KEYRING}] ${GH_REPO} stable main"
}

# Installs gh from GitHub's package repository, as GitHub's install guide
# does, so apt keeps it current. A system path that stays the same across
# updates matters here: `gh auth setup-git` writes gh's path into git's
# config. The agent logs gh in later, with a token of the user's choosing.
# Without gh, the repository and key go, so apt keeps working.
install_gh() {
    ((GH_KEY_READY == 1)) || return 0
    log "Installing the GitHub CLI"
    install -d -m 0755 /etc/apt/keyrings
    write_managed_file "$GH_KEYRING" 0644 root:root <"${WORK_DIR}/githubcli.gpg"
    write_managed_file "$GH_SOURCES" 0644 root:root < <(render_gh_sources "$(dpkg --print-architecture)")
    if apt_get update && apt_get install gh && [[ -x $GH_BIN ]]; then
        GH_STATUS="installed"
    else
        warn "The GitHub CLI could not be installed. The README shows how to install it later."
        rm -f "$GH_SOURCES" "$GH_KEYRING"
    fi
}

# ---------------------------------------------------------
# Step 9: Firewall: no public HTTP/HTTPS
# ---------------------------------------------------------

# Tailnet traffic is accepted by Tailscale's own rules before UFW sees it, so
# UFW only guards the public side; the tailnet policy decides what the
# operator's devices can reach.
close_public_web_ports() {
    log "Removing the public HTTP and HTTPS openings"
    ufw --force delete allow 80/tcp >/dev/null
    ufw --force delete allow 443/tcp >/dev/null
    if ufw status | grep -Eq '^(80|443)/tcp[[:space:]]'; then
        die "UFW still allows HTTP or HTTPS:"$'\n'"$(ufw status)"
    fi
}

# ---------------------------------------------------------
# Step 10: Check the agent's boundaries
# ---------------------------------------------------------

verify_agent_boundaries() {
    local -a problems=()
    log "Checking what ${AGENT_USER} can reach"
    if as_agent sudo -n true >/dev/null 2>&1; then
        problems+=("${AGENT_USER} can use sudo")
    fi
    if id -nG "$AGENT_USER" | tr ' ' '\n' | grep -qx docker; then
        problems+=("${AGENT_USER} is in the docker group")
    fi
    if [[ -S /run/docker.sock ]] && as_agent test -w /run/docker.sock; then
        problems+=("${AGENT_USER} can write the rootful Docker socket")
    fi
    if as_agent test -x "$APP_HOME"; then
        problems+=("${AGENT_USER} can enter ${APP_HOME}")
    fi
    if as_agent test -r "$SUDOERS_FILE"; then
        problems+=("${AGENT_USER} can read ${SUDOERS_FILE}")
    fi
    if [[ -d $BACKUP_ROOT ]] && as_agent test -x "$BACKUP_ROOT"; then
        problems+=("${AGENT_USER} can enter ${BACKUP_ROOT}")
    fi
    # Setting a value that is already set changes nothing when it is allowed.
    if as_agent tailscale set --ssh >/dev/null 2>&1; then
        problems+=("${AGENT_USER} can change Tailscale settings")
    fi
    if ((${#problems[@]} > 0)); then
        die "The ${AGENT_USER} account is not contained:"$'\n'"$(printf '  %s\n' "${problems[@]}")"
    fi
}

# ---------------------------------------------------------
# Step 11: The agent tools installer
# ---------------------------------------------------------

# Copies install-agent-tools.sh to /usr/local/bin, so the agent can install and
# update Claude Code, Codex, OpenCode, Pi and its other tools from any terminal
# without downloading this repository again. Running it is optional and left to
# you.
install_agent_tools_script() {
    local src
    src="$(dirname -- "$HARDEN_SCRIPT")/install-agent-tools.sh"
    if [[ ! -f $src ]]; then
        warn "install-agent-tools.sh is not next to setup-agent-server.sh; install the agent tools by hand (see the README)."
        return 0
    fi
    log "Installing ${AGENT_TOOLS_BIN}"
    install -m 0755 -o root -g root "$src" "$AGENT_TOOLS_BIN"
    AGENT_TOOLS_INSTALLED=1
}

# ---------------------------------------------------------
# Step 12: Files for the agent's home
# ---------------------------------------------------------

# Prints the regular files under $1, relative to it and sorted, one per line.
# Hidden files are included; links and other special files are not.
agent_home_files() {
    (cd -- "$1" && find . -type f -printf '%P\n' | LC_ALL=C sort)
}

# Copies the files in agent-home/, next to this script, to the same paths in
# the agent's home, such as AGENTS.md, the notes for every agent on what this
# server offers. They are written as the agent, so they belong to it and no
# write can follow a link in its home.
install_agent_home() {
    local src file
    src="$(dirname -- "$HARDEN_SCRIPT")/${AGENT_HOME_SRC}"
    if [[ ! -d $src ]]; then
        warn "${AGENT_HOME_SRC}/ is not next to setup-agent-server.sh; ${AGENT_USER}'s home gets no ${AGENT_NOTES}."
        return 0
    fi
    log "Copying ${AGENT_HOME_SRC}/ to ${AGENT_HOME}"
    while IFS= read -r file <&3; do
        as_agent mkdir -p -- "$(dirname -- "$file")"
        as_agent tee -- "$file" >/dev/null <"${src}/${file}"
    done 3< <(agent_home_files "$src")
}

render_claude_import() {
    printf '%s\n' \
        "Notes on this server for every agent, shared with Codex, OpenCode and Pi through their global instruction files:" \
        "@~/${AGENT_NOTES}"
}

# Makes Claude Code, Codex, OpenCode and Pi read ~/AGENTS.md in every project.
# Codex reads global instructions only from ~/.codex/AGENTS.md and never looks
# above a project's git root. OpenCode reads global instructions from
# ~/.config/opencode/AGENTS.md, and Pi from ~/.pi/agent/AGENTS.md. Claude Code
# reads an AGENTS.md above the project only when the project has no CLAUDE.md,
# but always loads ~/.claude/CLAUDE.md and its imports.
link_agent_notes() {
    as_agent test -f "$AGENT_NOTES" || return 0
    log "Pointing Claude Code, Codex, OpenCode and Pi at ~/${AGENT_NOTES}"
    as_agent mkdir -p .codex .claude .config/opencode .pi/agent
    as_agent ln -s "../${AGENT_NOTES}" ".codex/${AGENT_NOTES}"
    as_agent ln -s "../../${AGENT_NOTES}" ".config/opencode/${AGENT_NOTES}"
    as_agent ln -s "../../${AGENT_NOTES}" ".pi/agent/${AGENT_NOTES}"
    render_claude_import | as_agent tee .claude/CLAUDE.md >/dev/null
    AGENT_NOTES_INSTALLED=1
}

# ---------------------------------------------------------
# Step 13: Summary (the reboot is left to you)
# ---------------------------------------------------------

print_agent_summary() {
    local reboot="not required" name=${TAILNET_NAME:-<server-name>}
    if [[ -f /run/reboot-required ]]; then
        reboot="required"
        if [[ -f /run/reboot-required.pkgs ]]; then
            reboot+=" by $(sort -u /run/reboot-required.pkgs | paste -sd' ' -)"
        fi
    fi
    echo
    echo "Summary"
    echo "  Hostname: ${TS_HOSTNAME}, replacing the provider's ${PROVIDER_HOSTNAME}."
    echo "  Tailnet:  joined as ${name} with tags: ${TAILNET_TAGS}. Tailscale SSH is on."
    echo "            Apply the tailnet policy from the README before connecting: it allows"
    echo "            Tailscale SSH as ${AGENT_USER} only and limits which ports your devices reach."
    echo "  herdr:    add the machine as ${AGENT_USER}@${name} (Tailscale SSH, no key needed)."
    if ((AGENT_TOOLS_INSTALLED == 1)); then
        echo "  Tools:    as ${AGENT_USER}, run install-agent-tools for Claude Code, Codex, OpenCode,"
        echo "            Pi, Beads, herdr-core, mise, agent-browser and the context7 and depguard MCP servers."
    fi
    if ((AGENT_NOTES_INSTALLED == 1)); then
        echo "  Notes:    ${AGENT_HOME}/${AGENT_NOTES} tells every agent what this server offers."
        echo "            Claude Code, Codex, OpenCode and Pi read it in every project."
    fi
    echo "  Admin:    ssh -p ${SSH_PORT} ${APP_USER}@$(server_address)    (public fallback)"
    echo "            ssh -p ${SSH_PORT} ${APP_USER}@${name}    (over the tailnet)"
    echo "            Keep this session open until the admin login works from another terminal."
    echo "  Agent:    no sudo, no rootful Docker, home closed to others."
    echo "            Limits: MemoryMax=${AGENT_MEMORY_MAX} CPUQuota=${AGENT_CPU_QUOTA} TasksMax=${AGENT_TASKS_MAX}"
    echo "  Docker:   rootful daemon and containerd disabled; ${AGENT_USER} has rootless Docker."
    echo "  Browser:  Google Chrome for agent-browser: ${CHROME_STATUS}."
    echo "  GitHub:   GitHub CLI (gh): ${GH_STATUS}."
    if [[ $GH_STATUS == installed ]]; then
        echo "            Log it in as ${AGENT_USER} with a token, as the README shows."
    fi
    echo "  Firewall: public: TCP ${SSH_PORT} only. HTTP and HTTPS are closed."
    echo "  Cloud:    allow TCP port ${SSH_PORT} in your provider's firewall if it has one."
    echo "  Reboot:   ${reboot}. Reboot when convenient, after checking access."
    if [[ -d $BACKUP_DIR ]]; then
        echo "  Backups:  ${BACKUP_DIR}"
    fi
}

agent_main() {
    set -Eeuo pipefail
    shopt -s inherit_errexit
    load_harden
    trap 'on_error "$LINENO" "$BASH_COMMAND"' ERR
    trap cleanup EXIT
    export DEBIAN_FRONTEND=noninteractive
    export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
    umask 022

    # Checks first: nothing on the server changes until these pass. harden.sh
    # repeats its own checks before it changes anything.
    require_root
    check_os
    check_tools apt-get apt-cache curl od systemctl loginctl getent useradd usermod runuser install nproc sysctl \
        hostnamectl uname awk find dpkg timeout sha256sum cut
    check_fresh_server
    check_agent_fresh
    WORK_DIR=$(mktemp -d)
    resolve_inputs
    resolve_agent_inputs
    prefetch_tailscale_key
    prefetch_chrome_key
    prefetch_gh_key

    run_harden
    check_tools jq ufw
    BACKUP_DIR="${BACKUP_ROOT}/$(date +%Y%m%d-%H%M%S)-agent"
    set_server_name
    install_tailscale
    join_tailnet
    create_agent_user
    close_app_home
    configure_agent_slice
    disable_rootful_docker
    install_rootless_prereqs
    enable_agent_linger
    setup_rootless_docker
    install_chrome
    check_chrome_as_agent
    install_gh
    close_public_web_ports
    verify_agent_boundaries
    install_agent_tools_script
    install_agent_home
    link_agent_notes
    print_agent_summary
}

if [[ ${AGENT_SOURCE_ONLY:-} != 1 ]]; then
    agent_main "$@"
fi
