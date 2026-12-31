#!/usr/bin/env bash

#
# Installs and updates Chrome's headless shell, the browser agent-browser
# drives on the agent server, from Google's Chrome for Testing downloads. The
# headless shell is the build of Chrome that Playwright uses for headless
# pages: it renders pages as Chrome does, without the code for windows. In
# tests a session took about 100 MiB less memory than with Google Chrome.
#
# Usage: update-chrome-headless-shell [--install] [--force]
#
# Run it as root. Without options it installs the current Stable version when
# it differs from the installed one, as the daily timer does. --install first
# writes the AppArmor profile that lets the browser's sandbox create user
# namespaces and the timer that runs this script daily, then updates:
# setup-agent-server.sh runs it that way, and so can an older server.
# --force reinstalls the current Stable version.
#
# setup-agent-server.sh copies this script to
# /usr/local/sbin/update-chrome-headless-shell.
#
# Each version gets its own folder under /opt/chrome-headless-shell, and the
# `current` link moves to it in one step once it starts, so sessions already
# running keep their files. The version before it stays too.
#
# Chrome for Testing publishes no signatures or checksums for its downloads, so
# they are trusted on HTTPS from Google's storage alone, and only from the URL
# that the version and platform give.
#
# Everything below is defined in functions and chs_main runs on the last line,
# so a truncated download runs nothing.
#

readonly CHS_ROOT="/opt/chrome-headless-shell"
readonly CHS_CURRENT="${CHS_ROOT}/current"
readonly CHS_BIN="${CHS_CURRENT}/chrome-headless-shell"
readonly CHS_SELF="/usr/local/sbin/update-chrome-headless-shell"
readonly CHS_VERSIONS_URL="https://googlechromelabs.github.io/chrome-for-testing/last-known-good-versions-with-downloads.json"
readonly CHS_DOWNLOAD_BASE="https://storage.googleapis.com/chrome-for-testing-public"
readonly CHS_APPARMOR_PROFILE="/etc/apparmor.d/agent-vps-chrome-headless-shell"
readonly CHS_SERVICE="/etc/systemd/system/update-chrome-headless-shell.service"
readonly CHS_TIMER="/etc/systemd/system/update-chrome-headless-shell.timer"
readonly CHS_LOCK="/run/lock/update-chrome-headless-shell.lock"
readonly CHS_MANAGED_HEADER="# Managed by update-chrome-headless-shell (agent-vps)."
# The downloaded browser runs as this account for its checks, never as root.
readonly CHS_CHECK_USER="nobody"

CHS_WORK_DIR=""

chs_log() { printf '==> %s\n' "$*"; }

chs_die() {
    printf 'Error: %s\n' "$*" >&2
    exit 1
}

chs_usage() {
    echo "Usage: update-chrome-headless-shell [--install] [--force]"
}

chs_cleanup() {
    if [[ -n $CHS_WORK_DIR && -d $CHS_WORK_DIR ]]; then
        rm -rf -- "$CHS_WORK_DIR"
    fi
}

# Prints Chrome for Testing's name for the dpkg architecture $1. It publishes
# the headless shell for Linux on amd64 and arm64 only.
chs_platform() {
    case $1 in
        amd64) echo linux64 ;;
        arm64) echo linux-arm64 ;;
        *) return 1 ;;
    esac
}

chs_valid_version() { [[ $1 =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; }

# Prints the URL of the headless shell at version $1 for platform $2: the only
# address this script downloads it from.
chs_download_url() {
    printf '%s/%s/%s/chrome-headless-shell-%s.zip' "$CHS_DOWNLOAD_BASE" "$1" "$2" "$2"
}

# Reads Chrome for Testing's version list on stdin and prints the Stable
# version, when the list offers the headless shell for platform $1 at the URL
# that version gives.
chs_stable_version() {
    local json version url
    json=$(cat) || return 1
    version=$(jq -r '.channels.Stable.version // empty' <<<"$json" 2>/dev/null) || return 1
    chs_valid_version "$version" || return 1
    url=$(jq -r --arg platform "$1" \
        '.channels.Stable.downloads["chrome-headless-shell"][]? | select(.platform == $platform) | .url' \
        <<<"$json" 2>/dev/null) || return 1
    [[ $url == "$(chs_download_url "$version" "$1")" ]] || return 1
    printf '%s' "$version"
}

# Prints the version that the `current` link in $1 points to, when its
# browser is there.
chs_installed_version() {
    local version
    version=$(readlink -- "${1}/current" 2>/dev/null) || return 1
    if chs_valid_version "$version" && [[ -x ${1}/${version}/chrome-headless-shell ]]; then
        printf '%s' "$version"
    else
        return 1
    fi
}

# Reads deb.deps, the Debian dependencies that come with the headless shell,
# from the file $1 and prints them on one line for `apt-get satisfy`. Every
# line must be a package with an optional version, or alternatives of those
# separated by |, so nothing else reaches apt. Blank lines are skipped.
chs_deps_line() {
    local line deps=""
    local -r dep='[a-z0-9][a-z0-9+.-]*( [(](<<|<=|=|>=|>>) [A-Za-z0-9.+:~-]+[)])?'
    [[ -s $1 ]] || return 1
    while IFS= read -r line || [[ -n $line ]]; do
        [[ -n $line ]] || continue
        [[ $line =~ ^${dep}( [|] ${dep})*$ ]] || return 1
        deps+="${deps:+, }${line}"
    done <"$1"
    [[ -n $deps ]] || return 1
    printf '%s' "$deps"
}

# Runs apt-get without prompts, waiting for another apt run such as
# unattended-upgrades to finish.
chs_apt_get() {
    apt-get -y -q -o DPkg::Lock::Timeout=600 \
        -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold "$@" </dev/null
}

chs_download() {
    curl --fail --silent --show-error --location --proto '=https' --tlsv1.2 \
        --connect-timeout 10 --max-time "$3" --retry 3 --output "$2" "$1"
}

# Points the `current` link in $1 at the version folder $2 in one step.
chs_switch() {
    ln -sfn -- "$2" "${1}/.current.new" && mv -Tf -- "${1}/.current.new" "${1}/current"
}

# Removes the version folders in $1 other than $2 and $3.
chs_prune() {
    local dir name
    for dir in "$1"/*/; do
        [[ -d $dir && ! -L ${dir%/} ]] || continue
        name=$(basename -- "$dir")
        if chs_valid_version "$name" && [[ $name != "$2" && $name != "${3:-}" ]]; then
            rm -rf -- "${1:?}/${name}"
        fi
    done
}

# Removes the work folders that interrupted runs left in $1.
chs_remove_stale_work() {
    local dir
    for dir in "$1"/.update.*/; do
        [[ -d $dir && ! -L ${dir%/} ]] || continue
        rm -rf -- "${dir%/}"
    done
}

chs_render_apparmor() {
    printf '%s\n' "$CHS_MANAGED_HEADER" \
        "# Lets the sandbox of Chrome's headless shell create the user namespaces" \
        "# that Ubuntu allows only to programs with a profile, as Ubuntu's own" \
        "# profile does for Google Chrome. It confines nothing else." \
        "" \
        "abi <abi/4.0>," \
        "include <tunables/global>" \
        "" \
        "profile agent-vps-chrome-headless-shell ${CHS_ROOT}/*/chrome-headless-shell flags=(unconfined) {" \
        "  userns," \
        "" \
        "  include if exists <local/agent-vps-chrome-headless-shell>" \
        "}"
}

chs_render_service() {
    printf '%s\n' "$CHS_MANAGED_HEADER" \
        "[Unit]" \
        "Description=Update Chrome's headless shell for agent-browser" \
        "Wants=network-online.target" \
        "After=network-online.target" \
        "" \
        "[Service]" \
        "Type=oneshot" \
        "ExecStart=${CHS_SELF}" \
        "Nice=10" \
        "IOSchedulingClass=idle"
}

chs_render_timer() {
    printf '%s\n' "$CHS_MANAGED_HEADER" \
        "[Unit]" \
        "Description=Update Chrome's headless shell for agent-browser daily" \
        "" \
        "[Timer]" \
        "OnCalendar=daily" \
        "RandomizedDelaySec=1h" \
        "Persistent=true" \
        "" \
        "[Install]" \
        "WantedBy=timers.target"
}

# Writes stdin to the root-owned file $1 with mode 0644, replacing it in one
# step.
chs_write_file() {
    local tmp
    [[ ! -L $1 ]] || chs_die "Refusing to write $1: it is a symlink."
    tmp=$(mktemp "$(dirname -- "$1")/.$(basename -- "$1").XXXXXX") || return 1
    cat >"$tmp" && chmod 0644 "$tmp" && chown root:root "$tmp" && mv -f -- "$tmp" "$1"
}

# Writes the AppArmor profile and the daily timer. Without AppArmor's user
# namespace restriction the profile has nothing to allow, so a server without
# apparmor_parser skips it.
chs_install_system_files() {
    [[ -x $CHS_SELF ]] \
        || chs_die "The timer runs ${CHS_SELF}, which is missing. Install this script there first: sudo install -m 0755 update-chrome-headless-shell.sh ${CHS_SELF}"
    if command -v apparmor_parser >/dev/null 2>&1 && [[ -d /etc/apparmor.d ]]; then
        chs_log "Writing the AppArmor profile ${CHS_APPARMOR_PROFILE}"
        chs_write_file "$CHS_APPARMOR_PROFILE" < <(chs_render_apparmor)
        apparmor_parser -r -W "$CHS_APPARMOR_PROFILE" || chs_die "AppArmor could not load ${CHS_APPARMOR_PROFILE}."
    elif [[ $(sysctl -n kernel.apparmor_restrict_unprivileged_userns 2>/dev/null) == 1 ]]; then
        chs_die "AppArmor restricts user namespaces, but apparmor_parser is missing, so the browser's sandbox could not start."
    fi
    chs_log "Installing the daily update timer"
    chs_write_file "$CHS_SERVICE" < <(chs_render_service)
    chs_write_file "$CHS_TIMER" < <(chs_render_timer)
    systemctl daemon-reload
    systemctl enable --quiet --now "$(basename -- "$CHS_TIMER")"
}

# Runs the browser in the folder $1 as an unprivileged account and checks that
# its libraries are there and that it is version $2.
chs_check_browser() {
    local bin=${1}/chrome-headless-shell missing reported
    [[ -x $bin ]] || chs_die "The download has no chrome-headless-shell."
    missing=$(runuser -u "$CHS_CHECK_USER" -- ldd "$bin" 2>&1 | grep 'not found' || true)
    [[ -z $missing ]] || chs_die "Chrome's headless shell ${2} is missing libraries:"$'\n'"${missing}"
    reported=$(runuser -u "$CHS_CHECK_USER" -- timeout 60 "$bin" --version 2>/dev/null) \
        || chs_die "Chrome's headless shell ${2} does not start."
    reported=${reported%"${reported##*[![:space:]]}"}
    [[ $reported == *" ${2}" ]] || chs_die "The download reports '${reported}', not version ${2}."
}

# Installs the current Stable version for platform $1, unless it is installed
# already and $2 is 0.
chs_update() {
    local platform=$1 force=$2 json version installed url deps unpacked target
    chs_log "Checking Chrome for Testing's current Stable version"
    json=$(curl --fail --silent --show-error --location --proto '=https' --tlsv1.2 \
        --connect-timeout 10 --max-time 60 --retry 3 "$CHS_VERSIONS_URL") \
        || chs_die "Could not download Chrome for Testing's version list."
    version=$(chs_stable_version "$platform" <<<"$json") \
        || chs_die "Chrome for Testing's version list has no valid Stable headless shell for ${platform}."
    installed=$(chs_installed_version "$CHS_ROOT" || true)
    if [[ $installed == "$version" ]] && ((force == 0)); then
        chs_log "Chrome's headless shell ${version} is current"
        return 0
    fi

    install -d -m 0755 -o root -g root "$CHS_ROOT"
    chs_remove_stale_work "$CHS_ROOT"
    CHS_WORK_DIR=$(mktemp -d "${CHS_ROOT}/.update.XXXXXX")
    url=$(chs_download_url "$version" "$platform")
    chs_log "Downloading Chrome's headless shell ${version}"
    chs_download "$url" "${CHS_WORK_DIR}/headless-shell.zip" 900 || chs_die "Could not download ${url}."
    unzip -q "${CHS_WORK_DIR}/headless-shell.zip" -d "${CHS_WORK_DIR}/unpacked" || chs_die "Could not unpack ${url}."
    rm -f -- "${CHS_WORK_DIR}/headless-shell.zip"
    unpacked="${CHS_WORK_DIR}/unpacked/chrome-headless-shell-${platform}"
    [[ -d $unpacked && ! -L $unpacked ]] || chs_die "The download has no chrome-headless-shell-${platform} folder."
    chown -R root:root "$CHS_WORK_DIR"
    chmod -R u+rwX,go=rX "$CHS_WORK_DIR"

    # The dependencies change rarely, so apt runs only when they differ from
    # the installed version's, or with --force.
    deps=$(chs_deps_line "${unpacked}/deb.deps") || chs_die "The download's deb.deps is missing or malformed."
    if [[ -z $installed ]] || ((force == 1)) || ! cmp -s "${unpacked}/deb.deps" "${CHS_ROOT}/${installed}/deb.deps"; then
        chs_log "Installing the libraries Chrome's headless shell needs"
        chs_apt_get update || chs_die "apt-get update failed."
        chs_apt_get satisfy "$deps" || chs_die "Could not install the libraries Chrome's headless shell needs."
    fi
    chs_check_browser "$unpacked" "$version"

    target="${CHS_ROOT}/${version}"
    if [[ -e $target ]]; then
        # Only with --force: the version being replaced may be the current one.
        mv -T -- "$target" "${CHS_WORK_DIR}/replaced"
    fi
    mv -T -- "$unpacked" "$target"
    chs_switch "$CHS_ROOT" "$version"
    chs_prune "$CHS_ROOT" "$version" "$installed"
    chs_log "Installed Chrome's headless shell ${version} as ${CHS_BIN}"
}

chs_main() {
    set -Eeuo pipefail
    export DEBIAN_FRONTEND=noninteractive
    export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
    umask 022
    local install=0 force=0 arg tool platform
    for arg in "$@"; do
        case $arg in
            --install) install=1 ;;
            --force) force=1 ;;
            -h | --help)
                chs_usage
                return 0
                ;;
            *)
                chs_usage >&2
                return 2
                ;;
        esac
    done
    ((EUID == 0)) || chs_die "Run this as root, for example with sudo."
    for tool in apt-get curl dpkg flock jq runuser unzip; do
        command -v "$tool" >/dev/null 2>&1 || chs_die "${tool} is required but not installed."
    done
    platform=$(chs_platform "$(dpkg --print-architecture)") \
        || chs_die "Chrome for Testing publishes no headless shell for $(dpkg --print-architecture)."
    exec 9>"$CHS_LOCK"
    flock -n 9 || chs_die "Another update-chrome-headless-shell is running."
    trap chs_cleanup EXIT
    if ((install == 1)); then
        chs_install_system_files
    fi
    chs_update "$platform" "$force"
}

if [[ ${CHS_SOURCE_ONLY:-} != 1 ]]; then
    chs_main "$@"
fi
