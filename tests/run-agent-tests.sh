#!/usr/bin/env bash
#
# Regression checks for setup-agent-server.sh, install-agent-tools.sh and
# update-chrome-headless-shell.sh. Runs
# as a regular user, needs no network and changes nothing outside a temporary
# directory. The checks for harden.sh itself live in tests/run-tests.sh.
#
# Usage: bash tests/run-agent-tests.sh
#

set -uo pipefail

ROOT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SCRIPT="${ROOT_DIR}/setup-agent-server.sh"
HARDEN="${ROOT_DIR}/harden.sh"
TOOLS="${ROOT_DIR}/install-agent-tools.sh"
UPDATER="${ROOT_DIR}/update-chrome-headless-shell.sh"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

TESTS=0
FAILURES=0

pass() {
    TESTS=$((TESTS + 1))
    printf 'ok   %s\n' "$1"
}

fail() {
    TESTS=$((TESTS + 1))
    FAILURES=$((FAILURES + 1))
    printf 'FAIL %s\n' "$1"
    if [[ -n ${2:-} ]]; then
        printf '     %s\n' "$2"
    fi
}

# check "description" command...: passes when the command succeeds.
check() {
    local description=$1
    shift
    if "$@"; then pass "$description"; else fail "$description"; fi
}

# check_not "description" command...: passes when the command fails.
check_not() {
    local description=$1
    shift
    if "$@"; then fail "$description"; else pass "$description"; fi
}

# check_eq "description" expected actual
check_eq() {
    if [[ $2 == "$3" ]]; then
        pass "$1"
    else
        fail "$1" "expected $(printf '%q' "$2"), got $(printf '%q' "$3")"
    fi
}

if ((EUID == 0)); then
    echo "Run these tests as a regular user: they execute truncated copies of setup-agent-server.sh." >&2
    exit 1
fi

echo "# Static checks"
check "setup-agent-server.sh parses" bash -n "$SCRIPT"
check "install-agent-tools.sh parses" bash -n "$TOOLS"
check "update-chrome-headless-shell.sh parses" bash -n "$UPDATER"
if command -v shellcheck >/dev/null 2>&1; then
    check "shellcheck passes" shellcheck -x "$SCRIPT" "$TOOLS" "$UPDATER" "${BASH_SOURCE[0]}"
else
    echo "skip shellcheck is not installed"
fi
check_eq "setup-agent-server.sh ends with the main guard" "fi" "$(tail -n 1 "$SCRIPT")"
check_eq "install-agent-tools.sh ends with the main guard" "fi" "$(tail -n 1 "$TOOLS")"
check_eq "update-chrome-headless-shell.sh ends with the main guard" "fi" "$(tail -n 1 "$UPDATER")"

# Function names defined by a script when sourced on its own.
list_functions() {
    env -i PATH="$PATH" bash -c "$1=1 source '$2' >/dev/null 2>&1; declare -F" | awk '{ print $3 }' | sort
}
clashes=$(comm -12 <(list_functions HARDEN_SOURCE_ONLY "$HARDEN") <(list_functions AGENT_SOURCE_ONLY "$SCRIPT") | paste -sd' ' -)
check_eq "no function shares a name with harden.sh, which is loaded on top" "" "$clashes"
# These tests load all three scripts into one shell, next to their own helpers.
test_helpers=$(printf '%s\n' pass fail check check_not check_eq list_functions has_function resolves_harden_inputs \
    calls_in_order fake_download installer_env in_fake_home is_known_tool summary_with gh_key_ready \
    rules_decision tools_work_dir_env versions_json | sort)
clashes=$(comm -12 <(sort -u <(list_functions HARDEN_SOURCE_ONLY "$HARDEN") <(list_functions AGENT_SOURCE_ONLY "$SCRIPT") \
    <(printf '%s\n' "$test_helpers")) <(list_functions AGENT_TOOLS_SOURCE_ONLY "$TOOLS") | paste -sd' ' -)
check_eq "install-agent-tools.sh shares no function name with the other scripts or these tests" "" "$clashes"
clashes=$(comm -12 <(sort -u <(list_functions HARDEN_SOURCE_ONLY "$HARDEN") <(list_functions AGENT_SOURCE_ONLY "$SCRIPT") \
    <(list_functions AGENT_TOOLS_SOURCE_ONLY "$TOOLS") <(printf '%s\n' "$test_helpers")) \
    <(list_functions CHS_SOURCE_ONLY "$UPDATER") | paste -sd' ' -)
check_eq "update-chrome-headless-shell.sh shares no function name with the other scripts or these tests" "" "$clashes"

echo "# Truncated download"
main_reached='Run this script as root|harden.sh not found next to'
total=$(wc -l <"$SCRIPT")
reached_main=0
for ((n = 1; n < total; n++)); do
    if head -n "$n" "$SCRIPT" | (cd "$TMP" && bash 2>&1) | grep -Eq "$main_reached"; then
        reached_main=$n
        break
    fi
done
check_eq "no truncated copy runs main" 0 "$reached_main"
check "the complete script runs main" bash -c "bash '${SCRIPT}' 2>&1 | grep -q 'Run this script as root'"
mkdir -p "${TMP}/alone"
cp "$SCRIPT" "${TMP}/alone/"
check "refuses to run without harden.sh next to it" \
    bash -c "bash '${TMP}/alone/setup-agent-server.sh' 2>&1 | grep -q 'harden.sh not found next to'"
tools_reached='Usage: install-agent-tools \[--only'
total=$(wc -l <"$TOOLS")
reached_main=0
for ((n = 1; n < total; n++)); do
    if head -n "$n" "$TOOLS" | (cd "$TMP" && bash -s -- --help 2>&1) | grep -Eq "$tools_reached"; then
        reached_main=$n
        break
    fi
done
check_eq "no truncated copy of install-agent-tools.sh runs main" 0 "$reached_main"
check "the complete install-agent-tools.sh runs main" \
    bash -c "bash '${TOOLS}' --help 2>&1 | grep -Eq '${tools_reached}'"
updater_reached='Usage: update-chrome-headless-shell'
total=$(wc -l <"$UPDATER")
reached_main=0
for ((n = 1; n < total; n++)); do
    if head -n "$n" "$UPDATER" | (cd "$TMP" && bash -s -- --help 2>&1) | grep -q "$updater_reached"; then
        reached_main=$n
        break
    fi
done
check_eq "no truncated copy of update-chrome-headless-shell.sh runs main" 0 "$reached_main"
check "the complete update-chrome-headless-shell.sh runs main" \
    bash -c "bash '${UPDATER}' --help 2>&1 | grep -q '${updater_reached}'"
check "update-chrome-headless-shell.sh refuses to run as a regular user" \
    bash -c "bash '${UPDATER}' 2>&1 | grep -q 'Run this as root'"
check_eq "update-chrome-headless-shell.sh rejects unknown options" 2 \
    "$(bash "$UPDATER" --unknown >/dev/null 2>&1; echo $?)"

# shellcheck source-path=SCRIPTDIR source=../setup-agent-server.sh
AGENT_SOURCE_ONLY=1 source "$SCRIPT"
load_harden

echo "# What setup-agent-server.sh uses from harden.sh"
# An upstream rename must fail here, not halfway through a server setup.
has_function() { declare -F "$1" >/dev/null; }
for name in log warn die on_error cleanup has_tty download apt_get os_codename require_root check_os \
    check_tools check_fresh_server resolve_inputs write_managed_file server_address; do
    check "harden.sh defines ${name}" has_function "$name"
done
for name in APP_USER APP_HOME DEFAULT_SSH_PORT SUDOERS_FILE BACKUP_ROOT WORK_DIR BACKUP_DIR; do
    check "harden.sh sets ${name}" test -v "$name"
done
resolves_harden_inputs() {
    local body
    body=$(declare -f resolve_inputs)
    [[ $body == *GITHUB_USERNAME* && $body == *SSH_PORT* ]]
}
check "resolve_inputs still sets GITHUB_USERNAME and SSH_PORT" resolves_harden_inputs

echo "# Input validation"
for key in tskey-auth-kAbCdEf1CNTRL-0123456789abcdefABCDEF tskey-auth-abcdefgh; do
    check "accepts auth key '${key:0:16}...'" validate_ts_authkey "$key"
done
for key in "" tskey-auth- tskey-client-kAbCdEf1CNTRL-0123456789 "tskey-auth-abcdefgh " $'tskey-auth-abcdefgh\nx' "tskey-auth-abc;defgh" sk-abcdefghijk; do
    check_not "rejects auth key $(printf '%q' "$key")" validate_ts_authkey "$key"
done
long_label=$(printf 'a%.0s' {1..63})
for name in agents a agent-box-1 A1 "$long_label"; do
    check "accepts hostname '${name}'" validate_ts_hostname "$name"
done
for name in "" -a a- "a b" a.b a_b "${long_label}a"; do
    check_not "rejects hostname '${name}'" validate_ts_hostname "$name"
done
for value in 85% 1% 100% 6G 512M 1073741824 infinity; do
    check "accepts AGENT_MEMORY_MAX '${value}'" validate_memory_max "$value"
done
for value in "" 0% 101% "85 %" % 6g 6GB -1 "85% " 0; do
    check_not "rejects AGENT_MEMORY_MAX '${value}'" validate_memory_max "$value"
done
for value in 90% 180% 360%; do
    check "accepts AGENT_CPU_QUOTA '${value}'" validate_cpu_quota "$value"
done
for value in "" 0% 90 1.5 infinity -90%; do
    check_not "rejects AGENT_CPU_QUOTA '${value}'" validate_cpu_quota "$value"
done
for value in 8192 1 infinity; do
    check "accepts AGENT_TASKS_MAX '${value}'" validate_tasks_max "$value"
done
for value in "" 0 -1 8k 1e3; do
    check_not "rejects AGENT_TASKS_MAX '${value}'" validate_tasks_max "$value"
done
check_not "rejects SSH port 22, taken by Tailscale SSH on the tailnet" validate_agent_ssh_port 22
check "accepts the default SSH port" validate_agent_ssh_port 20202
check "defaults the CPU quota to 90% of all cores" grep -Eq '^[1-9][0-9]*0%$' <<<"$(default_cpu_quota)"
check_eq "scales the CPU quota with the core count" "$(($(nproc) * 90))%" "$(default_cpu_quota)"

echo "# Server name"
check_eq "defaults to a neutral name" agent-vps "$(agent_server_name "")"
check "the default name is a valid hostname" validate_ts_hostname "$DEFAULT_SERVER_NAME"
check_eq "lowercases the name, as MagicDNS does" agent-box-1 "$(agent_server_name Agent-Box-1)"
ubuntu_hosts=$'127.0.0.1 localhost\n127.0.1.1 ubuntu-4gb-hel1-5\n\n::1 ip6-localhost ip6-loopback'
check_eq "renames the server in Ubuntu's hosts file" \
    $'127.0.0.1 localhost\n127.0.1.1 agent-vps\n\n::1 ip6-localhost ip6-loopback' \
    "$(render_etc_hosts agent-vps <<<"$ubuntu_hosts")"
cloud_hosts=$'# Your system has configured \'manage_etc_hosts\' as True.\n# 127.0.1.1 example\n127.0.1.1 ubuntu-4gb-hel1-5.localdomain ubuntu-4gb-hel1-5\n127.0.0.1 localhost\n\t127.0.1.1\tubuntu-4gb-hel1-5'
rendered=$(render_etc_hosts agent-vps <<<"$cloud_hosts")
check_eq "keeps one 127.0.1.1 line in a cloud-init hosts file" 1 "$(grep -c '^127\.0\.1\.1 ' <<<"$rendered")"
check_not "drops the provider's name" grep -q ubuntu-4gb-hel1-5 <<<"$rendered"
check "keeps comments" grep -qx '# 127.0.1.1 example' <<<"$rendered"
check "keeps the localhost line" grep -qx '127.0.0.1 localhost' <<<"$rendered"
check_eq "adds a 127.0.1.1 line when there is none" $'127.0.0.1 localhost\n127.0.1.1 agent-vps' \
    "$(render_etc_hosts agent-vps <<<'127.0.0.1 localhost')"
rendered=$(render_cloud_name agent-vps)
check "keeps cloud-init from setting the hostname" grep -qx 'preserve_hostname: true' <<<"$rendered"
check "gives cloud-init the hostname for /etc/hosts" grep -qx 'hostname: agent-vps' <<<"$rendered"
check "gives cloud-init the FQDN for /etc/hosts" grep -qx 'fqdn: agent-vps' <<<"$rendered"

echo "# Tailscale signing key"
printf '\x99\x01\x0d\x04' >"${TMP}/key_old"
printf '\xc6\x33\x04' >"${TMP}/key_new"
printf '%s\n' '-----BEGIN PGP PUBLIC KEY BLOCK-----' >"${TMP}/key_armored"
printf '<html>Not Found</html>' >"${TMP}/key_html"
: >"${TMP}/key_empty"
check "accepts an old-format binary key" is_openpgp_binary_key "${TMP}/key_old"
check "accepts a new-format binary key" is_openpgp_binary_key "${TMP}/key_new"
check_not "rejects an armored key" is_openpgp_binary_key "${TMP}/key_armored"
check_not "rejects an HTML error page" is_openpgp_binary_key "${TMP}/key_html"
check_not "rejects an empty download" is_openpgp_binary_key "${TMP}/key_empty"

echo "# Tailnet status"
if command -v jq >/dev/null 2>&1; then
    status_tagged='{"BackendState":"Running","Self":{"DNSName":"box.example-tailnet.ts.net.","Tags":["tag:agent-server","tag:other"]}}'
    status_untagged='{"BackendState":"Running","Self":{"DNSName":"box.example-tailnet.ts.net."}}'
    check_eq "reads the node's tags" "tag:agent-server tag:other" "$(tailnet_tags <<<"$status_tagged")"
    check_eq "reads no tags from an untagged node" "" "$(tailnet_tags <<<"$status_untagged")"
    check_eq "reads an empty tag list as untagged" "" "$(tailnet_tags <<<'{"Self":{"Tags":[]}}')"
    check_eq "reads the backend state" Running "$(tailnet_state <<<"$status_tagged")"
    check_eq "reads the MagicDNS name without the trailing dot" box.example-tailnet.ts.net "$(tailnet_dns_name <<<"$status_tagged")"
else
    echo "skip jq is not installed"
fi

echo "# Subordinate IDs"
: >"${TMP}/subid_empty"
check_eq "starts at 100000 in an empty file" 100000 "$(next_subid_start "${TMP}/subid_empty")"
printf '%s\n' "app:100000:65536" >"${TMP}/subid_one"
check_eq "starts after the existing range" 165536 "$(next_subid_start "${TMP}/subid_one")"
printf '%s\n' "a:300000:65536" "b:100000:65536" "# comment" "bad line" >"${TMP}/subid_many"
check_eq "starts after the highest range" 365536 "$(next_subid_start "${TMP}/subid_many")"
check_eq "counts a user's range" 65536 "$(subid_count app "${TMP}/subid_one")"
check_eq "counts 0 for a user without a range" 0 "$(subid_count agent "${TMP}/subid_one")"
printf '%s\n' "agentx:100000:65536" >"${TMP}/subid_prefix"
check_eq "does not match a user by prefix" 0 "$(subid_count agent "${TMP}/subid_prefix")"

echo "# Slice limits"
rendered=$(render_slice_limits 85% 360% 8192)
check "sets MemoryMax" grep -qx 'MemoryMax=85%' <<<"$rendered"
check "sets CPUQuota" grep -qx 'CPUQuota=360%' <<<"$rendered"
check "sets TasksMax" grep -qx 'TasksMax=8192' <<<"$rendered"
check "is a [Slice] unit section" grep -qx '\[Slice\]' <<<"$rendered"
rendered=$(render_user_delegate)
check "delegates the controllers rootless Docker needs" grep -qx 'Delegate=cpu cpuset io memory pids' <<<"$rendered"

slice="${TMP}/slice"
mkdir -p "$slice"
printf '%s\n' 7000000000 >"${slice}/memory.max"
printf '%s\n' 8192 >"${slice}/pids.max"
printf '%s\n' "360000 100000" >"${slice}/cpu.max"
check_eq "accepts limits in force" "" "$(check_slice_files "$slice" 85% 8192)"
printf '%s\n' max >"${slice}/memory.max"
check "reports an unlimited memory.max" grep -q '^memory.max' <<<"$(check_slice_files "$slice" 85% 8192)"
check_eq "accepts memory.max max when MemoryMax is infinity" "" "$(check_slice_files "$slice" infinity 8192)"
printf '%s\n' 4096 >"${slice}/pids.max"
check "reports a different pids.max" grep -q '^pids.max' <<<"$(check_slice_files "$slice" infinity 8192)"
printf '%s\n' "max 100000" >"${slice}/cpu.max"
check "reports an unlimited cpu.max" grep -q '^cpu.max' <<<"$(check_slice_files "$slice" infinity 4096)"
check_eq "reports every missing file" 3 "$(check_slice_files "${TMP}/no-slice" 85% 8192 | wc -l)"

printf '%s\n' "cpuset cpu io memory pids" >"${TMP}/controllers_all"
check_eq "finds every delegated controller" "" "$(missing_controllers "cpu io memory pids" "${TMP}/controllers_all")"
printf '%s\n' "memory pids" >"${TMP}/controllers_some"
check_eq "names controllers that are not delegated" "cpu io " "$(missing_controllers "cpu io memory pids" "${TMP}/controllers_some")"

echo "# Agent tools installer"
check "install-agent-tools.sh sits next to setup-agent-server.sh" test -f "$TOOLS"
check_eq "setup-agent-server.sh installs it on the agent's PATH" /usr/local/bin/install-agent-tools "$AGENT_TOOLS_BIN"
calls_in_order() {
    local body
    body=$(declare -f "$1")
    [[ $body == *"$2"*"$3"* ]]
}
check "setup-agent-server.sh installs it after the boundary check" \
    calls_in_order agent_main verify_agent_boundaries install_agent_tools_script

echo "# Files for the agent's home"
check "${AGENT_HOME_SRC}/${AGENT_NOTES} sits next to setup-agent-server.sh" \
    test -f "${ROOT_DIR}/${AGENT_HOME_SRC}/${AGENT_NOTES}"
check "setup-agent-server.sh copies them after the boundary check" \
    calls_in_order agent_main verify_agent_boundaries install_agent_home
check "setup-agent-server.sh wires ${AGENT_NOTES} after copying it" \
    calls_in_order agent_main install_agent_home link_agent_notes
mkdir -p "${TMP}/home_src/.config/tool"
printf 'notes\n' >"${TMP}/home_src/AGENTS.md"
printf 'setting\n' >"${TMP}/home_src/.config/tool/settings"
ln -s AGENTS.md "${TMP}/home_src/link"
check_eq "lists regular files, hidden ones included, but no links" $'.config/tool/settings\nAGENTS.md' \
    "$(agent_home_files "${TMP}/home_src")"

# Runs a setup step with the agent's home in the folder FAKE_HOME.
in_fake_home() {
    (
        # shellcheck disable=SC2317,SC2329 # called indirectly by the setup step
        as_agent() { (cd "$FAKE_HOME" && "$@"); }
        "$@"
    ) >/dev/null 2>&1
}
FAKE_HOME="${TMP}/home"
mkdir -p "$FAKE_HOME"
check "copies the files" in_fake_home install_agent_home
check "copies ${AGENT_NOTES} to the agent's home" \
    cmp -s "${ROOT_DIR}/${AGENT_HOME_SRC}/${AGENT_NOTES}" "${TMP}/home/${AGENT_NOTES}"
check "wires ${AGENT_NOTES} into Claude Code, Codex, OpenCode and Pi" in_fake_home link_agent_notes
check_eq "links Codex's global instructions to it" "../${AGENT_NOTES}" "$(readlink "${TMP}/home/.codex/${AGENT_NOTES}")"
check "Codex's link reaches it" cmp -s "${TMP}/home/${AGENT_NOTES}" "${TMP}/home/.codex/${AGENT_NOTES}"
check_eq "links OpenCode's global instructions to it" "../../${AGENT_NOTES}" "$(readlink "${TMP}/home/.config/opencode/${AGENT_NOTES}")"
check "OpenCode's link reaches it" cmp -s "${TMP}/home/${AGENT_NOTES}" "${TMP}/home/.config/opencode/${AGENT_NOTES}"
check_eq "links Pi's global instructions to it" "../../${AGENT_NOTES}" "$(readlink "${TMP}/home/.pi/agent/${AGENT_NOTES}")"
check "Pi's link reaches it" cmp -s "${TMP}/home/${AGENT_NOTES}" "${TMP}/home/.pi/agent/${AGENT_NOTES}"
check "Claude Code's user memory imports it" grep -qx "@~/${AGENT_NOTES}" "${TMP}/home/.claude/CLAUDE.md"
FAKE_HOME="${TMP}/empty_home"
mkdir -p "$FAKE_HOME"
check "does nothing without ${AGENT_NOTES}" in_fake_home link_agent_notes
check_eq "wires nothing without ${AGENT_NOTES}" "" "$(ls -A "$FAKE_HOME")"

echo "# Chrome's headless shell"
check "Chrome's headless shell is published for amd64" chrome_supported_arch amd64
check "Chrome's headless shell is published for arm64" chrome_supported_arch arm64
check_not "Chrome's headless shell is not published for armhf" chrome_supported_arch armhf
check "checks the architecture before anything changes" calls_in_order agent_main check_chrome_arch run_harden
check "installs the browser after rootless Docker" calls_in_order agent_main setup_rootless_docker install_chrome
check "starts the browser as the agent after installing it" calls_in_order agent_main install_chrome check_chrome_as_agent
check "update-chrome-headless-shell.sh sits next to setup-agent-server.sh" test -f "$UPDATER"

# shellcheck source-path=SCRIPTDIR source=../update-chrome-headless-shell.sh
CHS_SOURCE_ONLY=1 source "$UPDATER"
check_eq "setup installs the updater where its timer runs it" "$CHS_SELF" "$CHROME_UPDATER_BIN"
check_eq "setup starts the browser the updater installs" "$CHS_BIN" "$CHROME_BIN"
check_eq "uses Chrome for Testing's platform for amd64" linux64 "$(chs_platform amd64)"
check_eq "uses Chrome for Testing's platform for arm64" linux-arm64 "$(chs_platform arm64)"
check_not "has no platform for armhf" chs_platform armhf
# Chrome for Testing's version list with the given Stable version and
# headless shell URL for linux64.
versions_json() {
    jq -cn --arg version "$1" --arg url "$2" '{channels: {Stable: {version: $version, downloads: {
        "chrome-headless-shell": [{platform: "linux64", url: $url},
            {platform: "linux-arm64", url: "https://storage.googleapis.com/chrome-for-testing-public/\($version)/linux-arm64/chrome-headless-shell-linux-arm64.zip"}]}}}}'
}
cft_url="https://storage.googleapis.com/chrome-for-testing-public/159.0.8154.112/linux64/chrome-headless-shell-linux64.zip"
check_eq "downloads from Chrome for Testing's address for the version" "$cft_url" "$(chs_download_url 159.0.8154.112 linux64)"
check_eq "reads the Stable version" 159.0.8154.112 "$(chs_stable_version linux64 < <(versions_json 159.0.8154.112 "$cft_url"))"
check_eq "reads the Stable version for arm64" 159.0.8154.112 \
    "$(chs_stable_version linux-arm64 < <(versions_json 159.0.8154.112 "$cft_url"))"
check_not "rejects a download from another address" \
    chs_stable_version linux64 < <(versions_json 159.0.8154.112 "https://example.com/chrome-headless-shell-linux64.zip")
check_not "rejects a download of another version" \
    chs_stable_version linux64 < <(versions_json 159.0.8154.112 "${cft_url/159.0.8154.112/158.0.1.1}")
check_not "rejects a list without the platform" chs_stable_version mac-arm64 < <(versions_json 159.0.8154.112 "$cft_url")
check_not "rejects a malformed version" chs_stable_version linux64 < <(versions_json '159.0.8154.112/../x' "$cft_url")
check_not "rejects a list that is not JSON" chs_stable_version linux64 <<<'<html>'
printf '%s\n' ca-certificates 'libasound2 (>= 1.0.17)' 'libcurl3-gnutls | libcurl3-nss | libcurl4 | libcurl3' \
    'libnspr4 (>= 2:4.9-2~)' 'libexpat1 (>= 2.1~beta3)' '' 'libgtk-3-0 (>= 3.9.10) | libgtk-4-1' >"${TMP}/deb.deps"
check_eq "joins deb.deps into one line for apt-get satisfy" \
    'ca-certificates, libasound2 (>= 1.0.17), libcurl3-gnutls | libcurl3-nss | libcurl4 | libcurl3, libnspr4 (>= 2:4.9-2~), libexpat1 (>= 2.1~beta3), libgtk-3-0 (>= 3.9.10) | libgtk-4-1' \
    "$(chs_deps_line "${TMP}/deb.deps")"
# shellcheck disable=SC2016 # must reach the check unexpanded
for line in 'libc6; touch /tmp/x' 'libc6, libevil' '-o APT::Get::x=y' 'libc6 $(id)' 'libc6 (>= 2.25' 'libc6 |' 'libc6 (~ 2.25)'; do
    printf '%s\n' ca-certificates "$line" >"${TMP}/bad.deps"
    check_not "rejects the deb.deps line $(printf '%q' "$line")" chs_deps_line "${TMP}/bad.deps"
done
: >"${TMP}/empty.deps"
check_not "rejects an empty deb.deps" chs_deps_line "${TMP}/empty.deps"
rendered=$(chs_render_apparmor)
check "lets the browser's sandbox create user namespaces" grep -qx '  userns,' <<<"$rendered"
check "attaches the profile to the browser in every version folder" grep -qxF \
    "profile agent-vps-chrome-headless-shell ${CHS_ROOT}/*/chrome-headless-shell flags=(unconfined) {" <<<"$rendered"
check "marks the profile as the updater's" grep -qxF "$CHS_MANAGED_HEADER" <<<"$rendered"
check_eq "the service runs the installed updater" "ExecStart=${CHS_SELF}" "$(chs_render_service | grep '^ExecStart=')"
check "the timer runs daily" grep -qx 'OnCalendar=daily' <<<"$(chs_render_timer)"
check "the timer catches up on runs missed while the server was off" grep -qx 'Persistent=true' <<<"$(chs_render_timer)"
check "the updater checks the download before switching to it" calls_in_order chs_update chs_check_browser chs_switch
check "the updater switches before removing old versions" calls_in_order chs_update chs_switch chs_prune
chs_root="${TMP}/chs"
mkdir -p "$chs_root"/{1.0.0.1,1.0.0.2,1.0.0.3,.update.abc,notes}
for version in 1.0.0.1 1.0.0.2 1.0.0.3; do
    printf '#!/bin/sh\n' >"${chs_root}/${version}/chrome-headless-shell"
    chmod +x "${chs_root}/${version}/chrome-headless-shell"
done
check_not "finds no installed version without the current link" chs_installed_version "$chs_root"
chs_switch "$chs_root" 1.0.0.2
check_eq "points the current link at a version" 1.0.0.2 "$(chs_installed_version "$chs_root")"
chs_switch "$chs_root" 1.0.0.3
check_eq "moves the current link to a new version" 1.0.0.3 "$(chs_installed_version "$chs_root")"
check_not "leaves no temporary link behind" test -L "${chs_root}/.current.new"
chs_prune "$chs_root" 1.0.0.3 1.0.0.2
check "keeps the current version" test -x "${chs_root}/1.0.0.3/chrome-headless-shell"
check "keeps the version before it" test -d "${chs_root}/1.0.0.2"
check_not "removes older versions" test -e "${chs_root}/1.0.0.1"
check "keeps the current link" test -L "${chs_root}/current"
check "keeps folders that are not versions" test -d "${chs_root}/notes"
check "leaves work folders to their own cleanup" test -d "${chs_root}/.update.abc"
chs_remove_stale_work "$chs_root"
check_not "removes work folders of interrupted runs" test -e "${chs_root}/.update.abc"
check "keeps versions when removing work folders" test -d "${chs_root}/1.0.0.3"
ln -sfn 9.9.9.9 "${chs_root}/current"
check_not "finds no installed version when its folder is missing" chs_installed_version "$chs_root"

echo "# GitHub CLI"
check_eq "writes the repository line from GitHub's install guide" \
    "deb [arch=amd64 signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
    "$(render_gh_sources amd64 | tail -n 1)"
check "marks the repository file as the script's" grep -qxF "$AGENT_MANAGED_HEADER" <<<"$(render_gh_sources amd64)"
check_eq "uses the repository file from GitHub's install guide" /etc/apt/sources.list.d/github-cli.list "$GH_SOURCES"
printf 'key' >"${TMP}/gh_key"
check "accepts a file with the expected SHA-256" file_has_sha256 "${TMP}/gh_key" \
    2c70e12b7a0646f92279f427c7b38e7334d8e5389cff167a1dc30e73f826b683
check_not "rejects a file with another SHA-256" file_has_sha256 "${TMP}/gh_key" "$GH_KEYRING_SHA256"
# prefetch_gh_key with the download replaced by a copy of $1; prints whether
# the key is ready.
gh_key_ready() {
    (
        download() { cp "$KEY_SOURCE" "$2"; }
        WORK_DIR=$(mktemp -d -p "$TMP")
        KEY_SOURCE=$1
        prefetch_gh_key >/dev/null 2>&1
        printf '%s' "$GH_KEY_READY"
    )
}
check_eq "skips the GitHub CLI when its key has another SHA-256" 0 "$(gh_key_ready "${TMP}/gh_key")"
check_eq "skips the GitHub CLI when its key can't be downloaded" 0 "$(gh_key_ready "${TMP}/missing_gh_key")"
check "downloads GitHub's key before anything changes" calls_in_order agent_main prefetch_gh_key run_harden
check "installs the GitHub CLI after Chrome" calls_in_order agent_main check_chrome_as_agent install_gh

# shellcheck source-path=SCRIPTDIR source=../install-agent-tools.sh
AGENT_TOOLS_SOURCE_ONLY=1 source "$TOOLS"
check "checks the account before installing anything" \
    calls_in_order tools_main check_tools_account install_selected_tools
is_known_tool() { tool_command "$1" >/dev/null; }
for tool in "${AGENT_TOOLS[@]}"; do
    check "${tool} is a known tool" is_known_tool "$tool"
    check "${tool} has an installer" has_function "install_${tool//-/_}"
done
check_eq "herdr installs hc" hc "$(tool_command herdr)"
check_eq "context7 installs no command" "" "$(tool_command context7)"
check_eq "depguard installs no command" "" "$(tool_command depguard)"
check_not "has no command for an unknown tool" tool_command foo

check_eq "selects tools in install order, agents before beads" $'claude\ncodex\npi\nbeads' "$(select_tools beads,codex,pi,claude)"
check_eq "selects mise before agent-browser and the agents before context7" $'claude\nmise\nagent-browser\ncontext7' \
    "$(select_tools context7,agent-browser,mise,claude)"
check_eq "selects context7 before depguard and both after the agents" $'claude\ncontext7\ndepguard' \
    "$(select_tools depguard,context7,claude)"
check_eq "selects mise before Pi and Pi before beads" $'mise\npi\nbeads' "$(select_tools beads,pi,mise)"
check_eq "selects one tool" herdr "$(select_tools herdr)"
check_eq "selects a tool named twice once" claude "$(select_tools claude,claude)"
for list in "" foo claude,foo "claude codex" claude,,codex ,claude Claude; do
    check_not "rejects the tool list '${list}'" select_tools "$list"
done

parse_tools_args
check_eq "installs every tool by default" "${AGENT_TOOLS[*]}" "${TOOLS_SELECTED[*]}"
check_eq "does not update by default" 0 "$TOOLS_UPDATE"
parse_tools_args --only codex,claude --update
check_eq "reads --only" "claude codex" "${TOOLS_SELECTED[*]}"
check_eq "reads --update" 1 "$TOOLS_UPDATE"
parse_tools_args --only=beads
check_eq "reads --only=" beads "${TOOLS_SELECTED[*]}"
for args in "--only foo" "--only" "--only=" "--bogus" "claude"; do
    # shellcheck disable=SC2086 # the arguments are split on purpose
    check_not "rejects arguments '${args}'" bash -c "AGENT_TOOLS_SOURCE_ONLY=1 source '${TOOLS}'; parse_tools_args ${args}" 2>/dev/null
done
check "prints usage for --help" bash -c "AGENT_TOOLS_SOURCE_ONLY=1 source '${TOOLS}'; parse_tools_args --help | grep -q '^Usage: install-agent-tools'"

check_not "accepts the agent's own group" admin_group "agent"
for groups in "app sudo" "admin" "users wheel" "agent docker" "root"; do
    check "refuses an account in '${groups}'" test -n "$(admin_group "$groups")"
done
check_eq "names the administrator group" sudo "$(admin_group "app adm sudo")"
# A stand-in sudo that succeeds, as it does for app through its sudoers file.
mkdir -p "${TMP}/sudo_ok"
printf '#!/bin/sh\nexit 0\n' >"${TMP}/sudo_ok/sudo"
chmod +x "${TMP}/sudo_ok/sudo"
check "refuses an account that can use sudo, whatever its groups" \
    bash -c "PATH='${TMP}/sudo_ok':\$PATH; AGENT_TOOLS_SOURCE_ONLY=1 source '${TOOLS}'; check_tools_account 2>&1 | grep -q 'can use sudo'"

# shellcheck disable=SC2016 # the installer expands it, not this shell
printf '#!/bin/sh\necho "ran with ${INSTALLER_SETTING:-nothing}"\n' >"${TMP}/installer_ok"
printf '<html>Not Found</html>' >"${TMP}/installer_html"
printf '\n#!/bin/sh\n' >"${TMP}/installer_late"
: >"${TMP}/installer_empty"
check "accepts an installer that starts with #!" looks_like_shell_script "${TMP}/installer_ok"
check_not "rejects an HTML error page as an installer" looks_like_shell_script "${TMP}/installer_html"
check_not "rejects an installer without #! on its first line" looks_like_shell_script "${TMP}/installer_late"
check_not "rejects an empty installer download" looks_like_shell_script "${TMP}/installer_empty"

# run_installer with downloads from local files instead of the network.
installer_env() {
    (
        fake_download() { cp "$1" "$2"; }
        tools_download() { fake_download "$@"; }
        TOOLS_WORK_DIR=$(mktemp -d -p "$TMP")
        HOME=$TMP
        run_installer "$@"
    )
}
check_eq "runs a downloaded installer with its settings" "ran with yes" \
    "$(installer_env test "${TMP}/installer_ok" sh INSTALLER_SETTING=yes)"
check_eq "runs a downloaded installer without settings" "ran with nothing" \
    "$(installer_env test "${TMP}/installer_ok" sh)"
check_not "does not run an HTML error page" installer_env test "${TMP}/installer_html" sh 2>/dev/null
check_not "fails when the download fails" installer_env test "${TMP}/missing" sh 2>/dev/null

# A failed transfer can leave a valid-looking partial script. Report the
# actual failure and destination, and never run that partial installer.
for fake_download_status in 23 6; do
    (
        tools_download() {
            cp "${TMP}/installer_ok" "$2"
            return "$fake_download_status"
        }
        TOOLS_WORK_DIR="${TMP}/download_failure_${fake_download_status}"
        mkdir -p "$TOOLS_WORK_DIR"
        run_installer test https://example.com/install.sh sh
    ) >"${TMP}/download_failure_${fake_download_status}.log" 2>&1
    check_eq "fails after curl exit ${fake_download_status}" 1 "$?"
    check "reports curl exit ${fake_download_status} and the destination" grep -qF \
        "to ${TMP}/download_failure_${fake_download_status}/test-install.sh (curl exit ${fake_download_status})" \
        "${TMP}/download_failure_${fake_download_status}.log"
    check_not "does not run a partial installer after curl exit ${fake_download_status}" grep -q 'ran with' \
        "${TMP}/download_failure_${fake_download_status}.log"
done
check "explains a local write failure" grep -qF 'curl could not write the local download file' \
    "${TMP}/download_failure_23.log"
check_not "does not label a DNS failure as a local write failure" grep -qF 'curl could not write the local download file' \
    "${TMP}/download_failure_6.log"

# Exercise a real vendor shell that creates its own temporary directory.
# The fake downloader rejects destinations outside the configured temp root,
# reproducing a download location that curl cannot write to.
cat >"${TMP}/installer_tmp" <<'EOF'
#!/bin/sh
set -eu
nested=$(mktemp -d)
printf '%s\n' "$TMPDIR" "$nested" >"$AGENT_TOOLS_TEST_TMP_LOG"
rmdir "$nested"
EOF
tools_work_dir_env() {
    (
        local variant=$1 test_base="${TMP}/workdir-$1" test_expected_temp_root
        HOME="${test_base}/home"
        TOOLS_WORK_DIR=""
        unset TMPDIR XDG_CACHE_HOME
        mkdir -p "$HOME"
        case $variant in
            default) test_expected_temp_root="${HOME}/.cache/install-agent-tools" ;;
            cache)
                export XDG_CACHE_HOME="${test_base}/cache"
                test_expected_temp_root="${XDG_CACHE_HOME}/install-agent-tools"
                ;;
            explicit)
                export TMPDIR="${test_base}/custom-tmp"
                test_expected_temp_root=$TMPDIR
                ;;
            invalid)
                export TMPDIR="${TMP}/installer_ok"
                ;;
        esac
        tools_prepare_work_dir
        [[ $variant != invalid ]] || return 0
        [[ $TMPDIR == "$test_expected_temp_root" ]] || return 1
        [[ $(dirname "$TOOLS_WORK_DIR") == "$TMPDIR" ]] || return 1
        [[ $(stat -c '%a' "$TOOLS_WORK_DIR") == 700 ]] || return 1
        tools_download() {
            case $2 in
                "$test_expected_temp_root"/run.*/test-install.sh) cp "${TMP}/installer_tmp" "$2" ;;
                *) return 23 ;;
            esac
        }
        export AGENT_TOOLS_TEST_TMP_LOG="${test_base}/installer.log"
        run_installer test https://example.com/install.sh sh || return 1
        [[ $(head -n 1 "$AGENT_TOOLS_TEST_TMP_LOG") == "$TMPDIR" ]] || return 1
        case $(tail -n 1 "$AGENT_TOOLS_TEST_TMP_LOG") in
            "$TMPDIR"/*) ;;
            *) return 1 ;;
        esac
        tools_cleanup
        [[ ! -e $TOOLS_WORK_DIR && -d $TMPDIR ]] || return 1
        [[ -z $(ls -A "$TMPDIR") ]]
    )
}
check "uses private cache scratch space for downloads and nested installers, then cleans up" tools_work_dir_env default
check "respects XDG_CACHE_HOME for installer scratch space" tools_work_dir_env cache
check "respects and exports an explicit TMPDIR" tools_work_dir_env explicit
check_not "refuses a TMPDIR that is a regular file" tools_work_dir_env invalid 2>/dev/null
check "prepares scratch space after the account check" calls_in_order tools_main check_tools_account tools_prepare_work_dir
check "prepares scratch space before installing tools" calls_in_order tools_main tools_prepare_work_dir install_selected_tools

(
    PATH=/usr/bin:/bin
    HOME=/home/someone
    use_local_bin
    printf '%s %s' "$LOCAL_BIN_ON_PATH" "$PATH"
) >"${TMP}/path_out"
check_eq "adds ~/.local/bin to PATH when it is missing" "0 /home/someone/.local/bin:/usr/bin:/bin" "$(cat "${TMP}/path_out")"
(
    PATH=/home/someone/.local/bin:/usr/bin
    HOME=/home/someone
    use_local_bin
    printf '%s %s' "$LOCAL_BIN_ON_PATH" "$PATH"
) >"${TMP}/path_out"
check_eq "leaves PATH alone when ~/.local/bin is on it" "1 /home/someone/.local/bin:/usr/bin" "$(cat "${TMP}/path_out")"

echo "# OpenCode"
opencode_home="${TMP}/opencode_home"
# shellcheck disable=SC2016 # expanded by the test shell, not this one
check "links OpenCode into ~/.local/bin and finds it without ~/.opencode/bin on PATH" bash -c '
    HOME=$1
    PATH=/usr/bin:/bin
    AGENT_TOOLS_SOURCE_ONLY=1 source "$2"
    use_local_bin
    run_installer() {
        mkdir -p "$HOME/.opencode/bin"
        printf "#!/bin/sh\n" >"$HOME/.opencode/bin/opencode"
        chmod +x "$HOME/.opencode/bin/opencode"
    }
    install_opencode || exit 1
    [[ -L "$HOME/.local/bin/opencode" ]] || exit 2
    [[ $(readlink "$HOME/.local/bin/opencode") == "$HOME/.opencode/bin/opencode" ]] || exit 3
    [[ $(command -v opencode) == "$HOME/.local/bin/opencode" ]] || exit 4
' _ "$opencode_home" "$TOOLS"

echo "# Pi"
pi_home="${TMP}/pi_home"
mkdir -p "${pi_home}/system-bin"
for runtime in node npm; do
    printf '#!/bin/sh\nexit 0\n' >"${pi_home}/system-bin/${runtime}"
    chmod +x "${pi_home}/system-bin/${runtime}"
done
# shellcheck disable=SC2016 # expanded by the test shell, not this one
check "links Pi into ~/.local/bin and finds it without ~/.pi/agent/bin on PATH" bash -c '
    HOME=$1
    PATH="$HOME/system-bin:/usr/bin:/bin"
    AGENT_TOOLS_SOURCE_ONLY=1 source "$2"
    use_local_bin
    run_installer() {
        mkdir -p "$HOME/.pi/agent/bin"
        printf "#!/bin/sh\n" >"$HOME/.pi/agent/bin/pi"
        chmod +x "$HOME/.pi/agent/bin/pi"
    }
    install_pi || exit 1
    [[ -L "$HOME/.local/bin/pi" ]] || exit 2
    [[ $(readlink "$HOME/.local/bin/pi") == "$HOME/.pi/agent/bin/pi" ]] || exit 3
    [[ $(command -v pi) == "$HOME/.local/bin/pi" ]] || exit 4
' _ "$pi_home" "$TOOLS"
# shellcheck disable=SC2016 # expanded by the test shell, not this one
check "uses mise's Node PATH when installing Pi without system Node or npm" bash -c '
    HOME=$1
    AGENT_TOOLS_SOURCE_ONLY=1 source "$2"
    command() {
        if [[ $1 == -v && ($2 == node || $2 == npm) ]]; then return 1; fi
        builtin command "$@"
    }
    tool_installed() { [[ $1 == mise ]]; }
    mise() {
        [[ $1 == exec && $2 == node@lts && $3 == -- && $4 == sh ]] || return 1
        printf /mise/node/bin
    }
    run_installer() { printf %s "$PATH"; return 1; }
    install_pi
' _ "$pi_home" "$TOOLS" | grep -qx /mise/node/bin
# shellcheck disable=SC2016 # expanded by the test shell, not this one
check_not "explains Pi's Node requirement without mise" bash -c '
    AGENT_TOOLS_SOURCE_ONLY=1 source "$1"
    command() {
        if [[ $1 == -v && ($2 == node || $2 == npm || $2 == mise) ]]; then return 1; fi
        builtin command "$@"
    }
    install_pi
' _ "$TOOLS" 2>/dev/null

echo "# mise"
mkdir -p "${TMP}/mise_home"
printf '%s\n' '# existing settings' >"${TMP}/mise_home/.bashrc"
(HOME="${TMP}/mise_home" && activate_mise_in_bashrc && activate_mise_in_bashrc)
check_eq "adds mise's activation to ~/.bashrc once" 1 "$(grep -cxF "$MISE_ACTIVATION" "${TMP}/mise_home/.bashrc")"
check "keeps what ~/.bashrc had" grep -qx '# existing settings' "${TMP}/mise_home/.bashrc"
check "activates the mise in ~/.local/bin" grep -q 'local/bin/mise activate bash' <<<"$MISE_ACTIVATION"
check "lets agent-browser's install script link its native binary" grep -q -- '--allow-scripts=agent-browser agent-browser' <<<"$(declare -f install_agent_browser)"
check_eq "makes Node LTS and uv the global defaults" "node@lts uv@latest" "${MISE_DEFAULTS[*]}"

echo "# agent-browser"
check_eq "points agent-browser at the browser the updater installs" "$CHS_BIN" "$AGENT_BROWSER_CHROME"
# shellcheck disable=SC2016 # matches the function's source text
check "writes the browser to agent-browser's user config" grep -q 'use_chrome_headless_shell "${HOME}/.agent-browser/config.json"' \
    <<<"$(declare -f install_agent_browser)"
ab_config="${TMP}/ab_home/.agent-browser/config.json"
check "creates agent-browser's user config" use_chrome_headless_shell "$ab_config"
check_eq "names Chrome's headless shell in it" "$AGENT_BROWSER_CHROME" "$(jq -r .executablePath "$ab_config")"
printf '{"headed": false}\n' >"$ab_config"
use_chrome_headless_shell "$ab_config"
check_eq "adds the browser to an existing config" "$AGENT_BROWSER_CHROME" "$(jq -r .executablePath "$ab_config")"
check_eq "keeps the config's other settings" false "$(jq -r .headed "$ab_config")"
printf '{"executablePath": "/usr/bin/chromium"}\n' >"$ab_config"
use_chrome_headless_shell "$ab_config"
check_eq "keeps a browser the config already names" /usr/bin/chromium "$(jq -r .executablePath "$ab_config")"
printf 'not json\n' >"$ab_config"
check_not "fails on a config that is not JSON" use_chrome_headless_shell "$ab_config" 2>/dev/null
check "leaves a config that is not JSON as it was" grep -qx 'not json' "$ab_config"

echo "# context7"
for key in ctx7sk-0123456789abcdef abc_DEF.123-xyz; do
    check "accepts the API key '${key}'" validate_context7_key "$key"
done
for key in "" short 'ctx7sk-abc"def' 'ctx7sk abcdefgh' $'ctx7sk-abcdefgh\nx' 'ctx7sk-abc}defgh'; do
    check_not "rejects the API key $(printf '%q' "$key")" validate_context7_key "$key"
done
check_eq "finds Codex's config in ~/.codex" /home/someone/.codex/config.toml \
    "$(HOME=/home/someone; unset CODEX_HOME; codex_config_file)"
check_eq "finds Codex's config in CODEX_HOME" /opt/codex/config.toml "$(CODEX_HOME=/opt/codex codex_config_file)"

# Stand-ins for claude and codex. Each logs its arguments; `mcp get` succeeds
# when the file registered-<name> exists.
stubs="${TMP}/stubs"
stub_path="${stubs}:/usr/local/bin:/usr/bin:/bin"
mkdir -p "$stubs"
for name in claude codex; do
    cat >"${stubs}/${name}" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >>"${stubs}/${name}.log"
if [ "\$1 \$2" = "mcp get" ]; then test -e "${stubs}/registered-${name}"; else exit 0; fi
EOF
    chmod +x "${stubs}/${name}"
done
check_not "context7 is not registered while the agents lack it" bash -c "PATH='${stubs}'; AGENT_TOOLS_SOURCE_ONLY=1 source '${TOOLS}'; context7_registered"
touch "${stubs}/registered-claude"
check_not "context7 is not registered while Codex lacks it" bash -c "PATH='${stubs}'; AGENT_TOOLS_SOURCE_ONLY=1 source '${TOOLS}'; context7_registered"
touch "${stubs}/registered-codex"
check "context7 is registered when every installed agent has it" bash -c "PATH='${stubs}'; AGENT_TOOLS_SOURCE_ONLY=1 source '${TOOLS}'; context7_registered"
check_not "context7 is not registered without agents" bash -c "PATH='${TMP}/no-bin'; AGENT_TOOLS_SOURCE_ONLY=1 source '${TOOLS}'; context7_registered"

: >"${stubs}/claude.log"
PATH="$stub_path" register_context7_claude "" >/dev/null
check_not "keeps Claude Code's registration without a new key" grep -q '^mcp add' "${stubs}/claude.log"
PATH="$stub_path" register_context7_claude ctx7sk-0123456789 >/dev/null
check "replaces Claude Code's registration with a new key" grep -q '^mcp remove --scope user context7$' "${stubs}/claude.log"
check_eq "registers context7 with Claude Code at user scope, with the key" \
    "mcp add --scope user --transport http context7 ${CONTEXT7_URL} --header Authorization: Bearer ctx7sk-0123456789" \
    "$(grep '^mcp add' "${stubs}/claude.log")"
rm "${stubs}/registered-claude"
: >"${stubs}/claude.log"
PATH="$stub_path" register_context7_claude "" >/dev/null
check_eq "registers context7 with Claude Code without a key" \
    "mcp add --scope user --transport http context7 ${CONTEXT7_URL}" "$(grep '^mcp add' "${stubs}/claude.log")"

rm "${stubs}/registered-codex"
mkdir -p "${TMP}/codex_home"
printf 'model = "gpt-5"' >"${TMP}/codex_home/config.toml"
PATH="$stub_path" CODEX_HOME="${TMP}/codex_home" register_context7_codex ctx7sk-0123456789 >/dev/null
check_not "writes Codex's config without codex mcp add, which starts a browser login" grep -q '^mcp add' "${stubs}/codex.log"
check "keeps Codex's other settings" grep -qx 'model = "gpt-5"' "${TMP}/codex_home/config.toml"
check "adds context7 to Codex's config" grep -qx '\[mcp_servers.context7\]' "${TMP}/codex_home/config.toml"
check "sends the key as an Authorization header, which Codex reads as the server's credential" \
    grep -qxF 'http_headers = { "Authorization" = "Bearer ctx7sk-0123456789" }' "${TMP}/codex_home/config.toml"
if python3 -c 'import tomllib' 2>/dev/null; then
    check_eq "leaves valid TOML with the server's URL" "$CONTEXT7_URL" \
        "$(python3 -c 'import sys, tomllib; print(tomllib.load(open(sys.argv[1], "rb"))["mcp_servers"]["context7"]["url"])' \
            "${TMP}/codex_home/config.toml")"
else
    echo "skip python3 with tomllib is not installed"
fi
check_not "has no header without a key" grep -q http_headers <<<"$(render_codex_context7 "")"
check_eq "finds Codex's folder in CODEX_HOME" /opt/codex "$(CODEX_HOME=/opt/codex codex_dir)"

echo "# OpenCode context7"
# OpenCode owns JSON/JSONC parsing and editing. The config command returns
# persisted source documents even while the cold MCP listing is empty.
opencode_stubs="${TMP}/opencode_stubs"
opencode_path="${opencode_stubs}:/usr/bin:/bin"
opencode_root="${TMP}/opencode_config"
mkdir -p "$opencode_stubs"
export OPENCODE_TEST_LOG="${TMP}/opencode.log" OPENCODE_TEST_ARGS="${TMP}/opencode.args" OPENCODE_TEST_CWD="${TMP}/opencode.cwd"
cat >"${opencode_stubs}/opencode" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"$OPENCODE_TEST_LOG"
printf '%s\n' "$@" >"$OPENCODE_TEST_ARGS"
pwd >"$OPENCODE_TEST_CWD"
case "$1 $2 $3" in
    "--standalone debug config")
        printf '%s\n' "${OPENCODE_TEST_CONFIG-[]}"
        exit "${OPENCODE_TEST_CONFIG_EXIT:-0}"
        ;;
    "mcp list ") printf '%s\n' 'No MCP servers configured' ;;
    "mcp add "*) exit "${OPENCODE_TEST_ADD_EXIT:-0}" ;;
    *) exit 2 ;;
esac
EOF
chmod +x "${opencode_stubs}/opencode"
opencode_registration=$(jq -cn --arg path "${opencode_root}/opencode/opencode.json" '
    [{type: "document", path: $path, info: {mcp: {servers: {context7: {
        type: "remote", url: "https://mcp.context7.com/mcp",
        headers: {Authorization: "Bearer ctx7sk-saved-key"}
    }}}}}]
')

check_eq "defaults OpenCode's config directory to ~/.config" "$(printenv HOME)/.config/opencode" \
    "$(unset XDG_CONFIG_HOME; opencode_config_dir)"
check_eq "respects XDG_CONFIG_HOME for OpenCode" "${opencode_root}/opencode" \
    "$(XDG_CONFIG_HOME="$opencode_root" opencode_config_dir)"
for extension in json jsonc; do
    config=$(jq --arg path "${opencode_root}/opencode/opencode.${extension}" '.[0].path = $path' <<<"$opencode_registration")
    PATH="$opencode_path" XDG_CONFIG_HOME="$opencode_root" OPENCODE_TEST_CONFIG="$config" \
        check "recognizes persisted global registration in ${extension}" opencode_context7_registered
done
PATH="$opencode_path" XDG_CONFIG_HOME="${opencode_root}/" OPENCODE_TEST_CONFIG="$opencode_registration" \
    check "normalizes the config path before matching source documents" opencode_context7_registered
PATH="$opencode_path" XDG_CONFIG_HOME="$opencode_root" \
    check_not "recognizes no registration in empty config sources" opencode_context7_registered
config=$(jq '.[0].info.mcp.servers = {"context7-extra": .[0].info.mcp.servers.context7}' <<<"$opencode_registration")
PATH="$opencode_path" XDG_CONFIG_HOME="$opencode_root" OPENCODE_TEST_CONFIG="$config" \
    check_not "matches only the context7 server name" opencode_context7_registered
for path in "$(printenv HOME)/opencode.json" /etc/opencode/opencode.json "${opencode_root}/opencode/project/example/opencode.json"; do
    config=$(jq --arg path "$path" '.[0].path = $path' <<<"$opencode_registration")
    PATH="$opencode_path" XDG_CONFIG_HOME="$opencode_root" OPENCODE_TEST_CONFIG="$config" \
        check_not "does not mistake ${path} for a user registration" opencode_context7_registered
done
PATH="$opencode_path" XDG_CONFIG_HOME="$opencode_root" OPENCODE_TEST_CONFIG_EXIT=9 opencode_context7_registered
check_eq "distinguishes a failed config read from an absent registration" 2 "$?"
for config in 'not JSON' '{}' ''; do
    PATH="$opencode_path" XDG_CONFIG_HOME="$opencode_root" OPENCODE_TEST_CONFIG="$config" opencode_context7_registered
    config_status=$?
    check_eq "rejects invalid config command output $(printf '%q' "$config")" 2 "$config_status"
done
PATH="$opencode_stubs" opencode_context7_registered 2>/dev/null
check_eq "reports missing jq as an unknown registration" 2 "$?"

: >"$OPENCODE_TEST_LOG"
PATH="$opencode_path" XDG_CONFIG_HOME="$opencode_root" OPENCODE_TEST_CONFIG="$opencode_registration" \
    check "keeps the saved API key even when a cold MCP listing would be empty" register_context7_opencode ""
check_eq "reads fresh saved config without rewriting an existing registration" '--standalone debug config' "$(cat "$OPENCODE_TEST_LOG")"
check_eq "checks registration outside the current project" "$(printenv HOME)" "$(cat "$OPENCODE_TEST_CWD")"

: >"$OPENCODE_TEST_LOG"
PATH="$opencode_path" XDG_CONFIG_HOME="$opencode_root" check "registers OpenCode with an API key through its CLI" \
    register_context7_opencode ctx7sk-0123456789
check_eq "passes the API key as one header argument at global scope" \
    $'mcp\nadd\ncontext7\n--global\n--url\nhttps://mcp.context7.com/mcp\n--header\nAuthorization=Bearer ctx7sk-0123456789' \
    "$(cat "$OPENCODE_TEST_ARGS")"
check_eq "uses mcp add to replace the entry without removing it or starting OAuth" \
    "mcp add context7 --global --url ${CONTEXT7_URL} --header Authorization=Bearer ctx7sk-0123456789" \
    "$(cat "$OPENCODE_TEST_LOG")"
check_eq "runs the global update outside the current project" "$(printenv HOME)" "$(cat "$OPENCODE_TEST_CWD")"

CONTEXT7_KEYLESS=0
PATH="$opencode_path" XDG_CONFIG_HOME="$opencode_root" check "registers OpenCode without an API key" register_context7_opencode ""
check_eq "omits headers when no API key is supplied" \
    $'mcp\nadd\ncontext7\n--global\n--url\nhttps://mcp.context7.com/mcp' "$(cat "$OPENCODE_TEST_ARGS")"
check_eq "reports anonymous Context7 rate limits" 1 "$CONTEXT7_KEYLESS"

: >"$OPENCODE_TEST_LOG"
PATH="$opencode_path" XDG_CONFIG_HOME="$opencode_root" OPENCODE_TEST_CONFIG_EXIT=9 \
    check_not "refuses to overwrite an unknown registration when config cannot be read" register_context7_opencode "" 2>/dev/null
check_eq "does not add a server after config cannot be read" '--standalone debug config' "$(cat "$OPENCODE_TEST_LOG")"
: >"$OPENCODE_TEST_LOG"
PATH="$opencode_path" XDG_CONFIG_HOME="$opencode_root" OPENCODE_TEST_CONFIG='not JSON' \
    check_not "refuses to overwrite a registration after malformed config output" register_context7_opencode "" 2>/dev/null
check_eq "does not add a server after malformed config output" '--standalone debug config' "$(cat "$OPENCODE_TEST_LOG")"
PATH="$opencode_path" XDG_CONFIG_HOME="$opencode_root" OPENCODE_TEST_ADD_EXIT=7 \
    check_not "propagates an MCP add failure" register_context7_opencode ctx7sk-0123456789

# The raw JSONC is never fed to jq. OpenCode's CLI handles each supported
# format; when both exist, a write could update the overridden JSON entry.
printf '{ // Existing JSONC\n "model": "example/model",\n}\n' >"${opencode_root}/opencode/opencode.jsonc"
PATH="$opencode_path" XDG_CONFIG_HOME="$opencode_root" check "delegates a JSONC-only update to OpenCode" \
    register_context7_opencode ctx7sk-jsonc
opencode_json_root="${TMP}/opencode_json"
mkdir -p "${opencode_json_root}/opencode"
printf '{"model":"example/model"}\n' >"${opencode_json_root}/opencode/opencode.json"
PATH="$opencode_path" XDG_CONFIG_HOME="$opencode_json_root" check "delegates a JSON-only update to OpenCode" \
    register_context7_opencode ctx7sk-json

printf '{"model":"example/model"}\n' >"${opencode_root}/opencode/opencode.json"
cp "${opencode_root}/opencode/opencode.json" "${TMP}/original-opencode.json"
cp "${opencode_root}/opencode/opencode.jsonc" "${TMP}/original-opencode.jsonc"
: >"$OPENCODE_TEST_LOG"
PATH="$opencode_path" XDG_CONFIG_HOME="$opencode_root" check_not "guards key updates when both config files exist" \
    register_context7_opencode ctx7sk-replacement 2>/dev/null
check_eq "makes no CLI write with conflicting config files" "" "$(cat "$OPENCODE_TEST_LOG")"
PATH="$opencode_path" XDG_CONFIG_HOME="$opencode_root" check_not "guards new anonymous registration when both files exist" \
    register_context7_opencode "" 2>/dev/null
check_eq "only reads config before refusing the ambiguous write" '--standalone debug config' "$(cat "$OPENCODE_TEST_LOG")"
PATH="$opencode_path" XDG_CONFIG_HOME="$opencode_root" OPENCODE_TEST_CONFIG="$opencode_registration" \
    check "keeps an existing registration with both config files" register_context7_opencode ""
check "leaves the JSON file alone" cmp -s "${opencode_root}/opencode/opencode.json" "${TMP}/original-opencode.json"
check "leaves the JSONC file alone" cmp -s "${opencode_root}/opencode/opencode.jsonc" "${TMP}/original-opencode.jsonc"
unset OPENCODE_TEST_LOG OPENCODE_TEST_ARGS OPENCODE_TEST_CWD

echo "# Pi context7"
pi_stubs="${TMP}/pi_stubs"
pi_path="${pi_stubs}:/usr/bin:/bin"
pi_config_home="${TMP}/pi_config_home"
mkdir -p "$pi_stubs"
export PI_TEST_LOG="${TMP}/pi.log" PI_TEST_ARGS="${TMP}/pi.args" PI_TEST_CWD="${TMP}/pi.cwd"
cat >"${pi_stubs}/pi" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"$PI_TEST_LOG"
printf '%s\n' "$@" >"$PI_TEST_ARGS"
pwd >"$PI_TEST_CWD"
exit "${PI_TEST_ADD_EXIT:-0}"
EOF
chmod +x "${pi_stubs}/pi"
mkdir -p "${pi_config_home}/.pi/agent"
printf '%s\n' '{"mcpServers":{"context7":{"url":"https://mcp.context7.com/mcp","headers":{"Authorization":"Bearer saved-key"}}}}' \
    >"${pi_config_home}/.pi/agent/mcp.json"
check_eq "defaults Pi's config directory to ~/.pi/agent" "${pi_config_home}/.pi/agent" \
    "$(HOME="$pi_config_home"; unset PI_CODING_AGENT_DIR; pi_config_dir)"
check_eq "respects PI_CODING_AGENT_DIR" /opt/pi "$(PI_CODING_AGENT_DIR=/opt/pi pi_config_dir)"
PATH="$pi_path" HOME="$pi_config_home" check "recognizes Pi's saved registration without network access" pi_context7_registered
PATH="$pi_path" HOME="$pi_config_home" PI_CODING_AGENT_DIR="${pi_config_home}/missing" pi_context7_registered
check_eq "distinguishes Pi's missing config from a read failure" 1 "$?"
printf 'not JSON\n' >"${pi_config_home}/.pi/agent/mcp.json"
PATH="$pi_path" HOME="$pi_config_home" pi_context7_registered
check_eq "rejects malformed Pi MCP config" 2 "$?"
: >"$PI_TEST_LOG"
PATH="$pi_path" HOME="$pi_config_home" check_not "refuses to rewrite malformed Pi MCP config" register_context7_pi "" 2>/dev/null
check_eq "makes no Pi CLI write after malformed config" "" "$(cat "$PI_TEST_LOG")"
printf '%s\n' '{"mcpServers":{"context7":{"url":"https://mcp.context7.com/mcp","headers":{"Authorization":"Bearer saved-key"}}}}' \
    >"${pi_config_home}/.pi/agent/mcp.json"
: >"$PI_TEST_LOG"
PATH="$pi_path" HOME="$pi_config_home" check "keeps Pi's registration without a new key" register_context7_pi ""
check_eq "makes no CLI call when Pi's registration is kept" "" "$(cat "$PI_TEST_LOG")"
PATH="$pi_path" HOME="$pi_config_home" check "registers Pi with an API key through its CLI" \
    register_context7_pi ctx7sk-0123456789
check_eq "passes Pi the URL and key as separate arguments" \
    $'mcp\nadd\ncontext7\n--url\nhttps://mcp.context7.com/mcp\n--header\nAuthorization=Bearer ctx7sk-0123456789' \
    "$(cat "$PI_TEST_ARGS")"
check_eq "runs Pi's global registration outside the current project" "$pi_config_home" "$(cat "$PI_TEST_CWD")"
printf '%s\n' '{"mcpServers":{}}' >"${pi_config_home}/.pi/agent/mcp.json"
CONTEXT7_KEYLESS=0
PATH="$pi_path" HOME="$pi_config_home" check "registers Pi without an API key" register_context7_pi ""
check_eq "omits Pi's headers without a key" \
    $'mcp\nadd\ncontext7\n--url\nhttps://mcp.context7.com/mcp' "$(cat "$PI_TEST_ARGS")"
check_eq "reports anonymous Context7 limits for Pi" 1 "$CONTEXT7_KEYLESS"
PATH="$pi_path" HOME="$pi_config_home" PI_TEST_ADD_EXIT=7 check_not "propagates Pi's MCP add failure" \
    register_context7_pi ctx7sk-0123456789
unset PI_TEST_LOG PI_TEST_ARGS PI_TEST_CWD

echo "# depguard"
# Prints the depguard command registered for the home directory $1.
expected_depguard() {
    printf '%s/.local/bin/mise -C %s exec node@lts -- npx -y depguard-cli@1.28.0 --mcp' "$1" "$1"
}
dep_home="${TMP}/depguard_home"
mkdir -p "$dep_home"
dep_command=$(expected_depguard "$dep_home")
check_eq "finds the pinned depguard version" 1.28.0 "$DEPGUARD_VERSION"
check_eq "runs depguard's npx through mise's full path, in the home directory, with Node LTS" \
    "$dep_command" "$(HOME=$dep_home depguard_command | paste -sd' ' -)"
check_eq "uses the mise that ~/.bashrc activates" "${dep_home}/.local/bin/mise" \
    "$(HOME=$dep_home depguard_command | head -n 1)"
check_eq "escapes quotes and backslashes in TOML strings" '"a\"b\\c"' "$(toml_string 'a"b\c')"
check "renders Codex's depguard table" grep -qx '\[mcp_servers.depguard\]' <<<"$(HOME=$dep_home render_codex_depguard)"
check "runs Codex's depguard from mise's full path, not from PATH" \
    grep -qxF "command = \"${dep_home}/.local/bin/mise\"" <<<"$(HOME=$dep_home render_codex_depguard)"
check "pins depguard and Node LTS in Codex's command args" \
    grep -qxF "args = [\"-C\", \"${dep_home}\", \"exec\", \"node@lts\", \"--\", \"npx\", \"-y\", \"depguard-cli@1.28.0\", \"--mcp\"]" \
    <<<"$(HOME=$dep_home render_codex_depguard)"

rm -f "${stubs}/registered-claude" "${stubs}/registered-codex"
: >"${stubs}/claude.log"
PATH="$stub_path" HOME="$dep_home" register_depguard_claude >/dev/null
check_eq "registers depguard with Claude Code at user scope" \
    "mcp add --scope user depguard -- ${dep_command}" \
    "$(grep '^mcp add' "${stubs}/claude.log")"
check_not "does not remove a missing Claude Code registration" \
    grep -q '^mcp remove' "${stubs}/claude.log"
touch "${stubs}/registered-claude"
: >"${stubs}/claude.log"
PATH="$stub_path" HOME="$dep_home" register_depguard_claude >/dev/null
check "replaces Claude Code's depguard registration on update" \
    grep -qx 'mcp remove --scope user depguard' "${stubs}/claude.log"

dep_codex="${TMP}/depguard_codex"
mkdir -p "$dep_codex"
printf 'model = "gpt-5"\n' >"${dep_codex}/config.toml"
: >"${stubs}/codex.log"
PATH="$stub_path" HOME="$dep_home" CODEX_HOME="$dep_codex" register_depguard_codex >/dev/null
check_not "writes Codex's depguard config without codex mcp add" grep -q '^mcp add' "${stubs}/codex.log"
check "keeps Codex's other settings with depguard" grep -qx 'model = "gpt-5"' "${dep_codex}/config.toml"
check "adds depguard to Codex's config" grep -qx '\[mcp_servers.depguard\]' "${dep_codex}/config.toml"
if python3 -c 'import tomllib' 2>/dev/null; then
    check_eq "leaves valid TOML with depguard's command" "$dep_command" \
        "$(python3 -c 'import sys, tomllib; s = tomllib.load(open(sys.argv[1], "rb"))["mcp_servers"]["depguard"]; print(" ".join([s["command"], *s["args"]]))' \
            "${dep_codex}/config.toml")"
fi
touch "${stubs}/registered-codex"
: >"${stubs}/codex.log"
PATH="$stub_path" HOME="$dep_home" CODEX_HOME="$dep_codex" register_depguard_codex >/dev/null
check "removes Codex's old depguard registration on update" \
    grep -qx 'mcp remove depguard' "${stubs}/codex.log"

export OPENCODE_TEST_LOG="${TMP}/depguard_opencode.log" OPENCODE_TEST_ARGS="${TMP}/depguard_opencode.args"
dep_opencode_root="${TMP}/depguard_opencode"
: >"$OPENCODE_TEST_LOG"
PATH="$opencode_path" HOME="$dep_home" XDG_CONFIG_HOME="$dep_opencode_root" check "registers depguard with OpenCode" \
    register_depguard_opencode
check_eq "passes OpenCode depguard's pinned command through mise at global scope" \
    $'mcp\nadd\ndepguard\n--global\n--\n'"${dep_command// /$'\n'}" \
    "$(cat "$OPENCODE_TEST_ARGS")"
dep_opencode_registration=$(jq -cn --arg path "${dep_opencode_root}/opencode/opencode.json" --arg command "$dep_command" '
    [{type: "document", path: $path, info: {mcp: {servers: {depguard: {
        type: "local", command: ($command | split(" "))
    }}}}}]
')
PATH="$opencode_path" XDG_CONFIG_HOME="$dep_opencode_root" OPENCODE_TEST_CONFIG="$dep_opencode_registration" \
    check "recognizes depguard's persisted OpenCode registration" opencode_depguard_registered
config=$(jq '.[0].info.mcp.servers = {"depguard-extra": .[0].info.mcp.servers.depguard}' <<<"$dep_opencode_registration")
PATH="$opencode_path" XDG_CONFIG_HOME="$dep_opencode_root" OPENCODE_TEST_CONFIG="$config" \
    check_not "matches only the depguard server name" opencode_depguard_registered
dep_opencode_conflict="${TMP}/depguard_opencode_conflict"
mkdir -p "${dep_opencode_conflict}/opencode"
printf '{}\n' >"${dep_opencode_conflict}/opencode/opencode.json"
printf '{}\n' >"${dep_opencode_conflict}/opencode/opencode.jsonc"
: >"$OPENCODE_TEST_LOG"
PATH="$opencode_path" XDG_CONFIG_HOME="$dep_opencode_conflict" check_not \
    "guards depguard registration when both OpenCode config files exist" register_depguard_opencode 2>/dev/null
check_eq "makes no OpenCode write for depguard with conflicting config files" "" "$(cat "$OPENCODE_TEST_LOG")"
PATH="$opencode_path" XDG_CONFIG_HOME="$dep_opencode_root" OPENCODE_TEST_ADD_EXIT=7 \
    check_not "propagates OpenCode's depguard add failure" register_depguard_opencode

export PI_TEST_LOG="${TMP}/depguard_pi.log" PI_TEST_ARGS="${TMP}/depguard_pi.args" PI_TEST_CWD="${TMP}/depguard_pi.cwd"
dep_pi_home="${TMP}/depguard_pi_home"
mkdir -p "${dep_pi_home}/.pi/agent"
printf 'not JSON\n' >"${dep_pi_home}/.pi/agent/mcp.json"
PATH="$pi_path" HOME="$dep_pi_home" pi_depguard_registered
check_eq "rejects malformed Pi MCP config for depguard" 2 "$?"
: >"$PI_TEST_LOG"
PATH="$pi_path" HOME="$dep_pi_home" check_not "refuses to rewrite malformed Pi MCP config for depguard" \
    register_depguard_pi 2>/dev/null
check_eq "makes no Pi CLI call after malformed depguard config" "" "$(cat "$PI_TEST_LOG")"
dep_pi_command=$(expected_depguard "$dep_pi_home")
jq -cn --arg command "$dep_pi_command" \
    '($command | split(" ")) as $words | {mcpServers: {depguard: {command: $words[0], args: $words[1:]}}}' \
    >"${dep_pi_home}/.pi/agent/mcp.json"
PATH="$pi_path" HOME="$dep_pi_home" check "recognizes Pi's depguard registration offline" pi_depguard_registered
printf '%s\n' '{"mcpServers":{}}' >"${dep_pi_home}/.pi/agent/mcp.json"
PATH="$pi_path" HOME="$dep_pi_home" check "registers depguard with Pi through its CLI" register_depguard_pi
check_eq "passes Pi depguard's pinned command through mise after --" \
    $'mcp\nadd\ndepguard\n--\n'"${dep_pi_command// /$'\n'}" "$(cat "$PI_TEST_ARGS")"
check_eq "runs Pi's depguard registration outside the current project" "$dep_pi_home" "$(cat "$PI_TEST_CWD")"
PATH="$pi_path" HOME="$dep_pi_home" PI_TEST_ADD_EXIT=7 check_not "propagates Pi's depguard add failure" \
    register_depguard_pi

rm -f "${stubs}/registered-claude" "${stubs}/registered-codex"
PATH="$stub_path" check_not "depguard is not registered while the agents lack it" \
    bash -c "PATH='${stub_path}'; AGENT_TOOLS_SOURCE_ONLY=1 source '${TOOLS}'; depguard_registered"
touch "${stubs}/registered-claude"
PATH="$stub_path" check_not "depguard is not registered while Codex lacks it" \
    bash -c "PATH='${stub_path}'; AGENT_TOOLS_SOURCE_ONLY=1 source '${TOOLS}'; depguard_registered"
touch "${stubs}/registered-codex"
PATH="$stub_path" check "depguard is registered when every installed agent has it" \
    bash -c "PATH='${stub_path}'; AGENT_TOOLS_SOURCE_ONLY=1 source '${TOOLS}'; depguard_registered"
check_not "depguard is not registered without agents" \
    bash -c "PATH='${TMP}/no-bin'; AGENT_TOOLS_SOURCE_ONLY=1 source '${TOOLS}'; depguard_registered"
check_not "depguard needs an installed agent" \
    bash -c "PATH='${TMP}/no-bin'; AGENT_TOOLS_SOURCE_ONLY=1 source '${TOOLS}'; install_depguard" 2>/dev/null
unset OPENCODE_TEST_LOG OPENCODE_TEST_ARGS PI_TEST_LOG PI_TEST_ARGS PI_TEST_CWD PI_TEST_ADD_EXIT

echo "# Codex rules"
codex_rules="${TMP}/codex_rules"
mkdir -p "${codex_rules}/rules"
printf 'prefix_rule(pattern = ["make"], decision = "allow")\n' >"${codex_rules}/rules/default.rules"
CODEX_HOME=$codex_rules write_codex_rules
CODEX_HOME=$codex_rules write_codex_rules
check "writes Codex's rules to their own file" cmp -s <(render_codex_rules) "${codex_rules}/rules/agent-vps.rules"
check_eq "leaves the rules Codex saved alone" 'prefix_rule(pattern = ["make"], decision = "allow")' \
    "$(cat "${codex_rules}/rules/default.rules")"
check_eq "leaves no temporary file next to them" "agent-vps.rules default.rules" \
    "$(find "${codex_rules}/rules" -mindepth 1 -printf '%f\n' | sort | paste -sd' ' -)"
check_eq "lets every agent read them" 644 "$(stat -c %a "${codex_rules}/rules/agent-vps.rules")"
check "writes the rules whenever codex is selected, installed or not" \
    grep -q 'write_codex_rules' <<<"$(declare -f install_selected_tools)"
if command -v codex >/dev/null 2>&1 && command -v jq >/dev/null 2>&1; then
    # The decision Codex makes for the command $@ with these rules alone.
    rules_decision() {
        codex execpolicy check --rules "${codex_rules}/rules/agent-vps.rules" -- "$@" 2>/dev/null \
            | jq -r '.decision // "none"'
    }
    # Commands Codex asked about in real reviews, with their paths, names and
    # ports.
    check_eq "allows worktrees at any path" allow \
        "$(rules_decision git worktree add --detach /tmp/app-review-4ms.3 app-4ms.3-scaffold)"
    check_eq "allows removing them" allow \
        "$(rules_decision git worktree remove -- /tmp/app-review-gl6)"
    check_eq "allows any container" allow "$(rules_decision docker run --rm app-review-053e846)"
    check_eq "allows any browser session" allow \
        "$(rules_decision agent-browser --session app-2mx-6b9c open http://127.0.0.1:3272)"
    check_eq "allows remote refs" allow "$(rules_decision git ls-remote origin refs/heads/main)"
    check_eq "allows a look at the ports" allow "$(rules_decision ss -ltn)"
    check_eq "leaves other git commands to Codex" none "$(rules_decision git push origin main)"
    check_eq "leaves project commands to Codex" none "$(rules_decision mise exec -- pnpm check)"
else
    echo "skip codex or jq is not installed, so Codex doesn't check the rules"
fi

echo "# Beads"
check_eq "beads installs bd" bd "$(tool_command beads)"
check "turns off bd's usage metrics right after installing it" grep -q 'bd metrics off' <<<"$(declare -f install_beads)"
# The summary, with the given tools installed and nothing else to report.
summary_with() {
    (
        installed=" $* "
        tool_installed() { [[ $installed == *" $1 "* ]]; }
        TOOLS_RESULTS=() TOOLS_FAILED=() LOCAL_BIN_ON_PATH=1 CONTEXT7_KEYLESS=0
        print_tools_summary
    )
}
check "the summary asks to trust Beads' hooks in Codex" grep -q 'Hooks need' <<<"$(summary_with codex beads)"
check_not "the summary asks nothing of Codex without hooks" grep -q 'Hooks need' <<<"$(summary_with claude codex)"
check_not "the summary asks nothing without Codex" grep -q 'Hooks need' <<<"$(summary_with claude beads)"

# How a Codex config with the given lines sets BEADS_ACTOR.
actor_state() { codex_beads_actor_state <(printf '%s\n' "$@"); }
check_eq "finds no BEADS_ACTOR in a config without shell_environment_policy.set" none \
    "$(actor_state 'model = "gpt-5"' '[shell_environment_policy]' 'inherit = "all"')"
check_eq "ignores a BEADS_ACTOR in another table" none "$(actor_state '[mcp_servers.x.env]' 'BEADS_ACTOR = "x"')"
check_eq "ignores a profile's shell_environment_policy" none \
    "$(actor_state '[profiles.p.shell_environment_policy]' 'set = { FOO = "1" }')"
check_eq "finds a [shell_environment_policy.set] table" table \
    "$(actor_state '[ shell_environment_policy.set ] # env' 'FOO = "1"')"
check_eq "finds a BEADS_ACTOR set in that table" set \
    "$(actor_state '[shell_environment_policy.set]' 'FOO = "1"' '"BEADS_ACTOR" = "me"')"
check_eq "finds an inline set" other "$(actor_state '[shell_environment_policy]' 'set = { FOO = "1" }')"
check_eq "finds dotted keys" other "$(actor_state 'shell_environment_policy.set.FOO = "1"')"
codex_actor="${TMP}/codex_actor"
mkdir -p "$codex_actor"
printf 'model = "gpt-5"\n' >"${codex_actor}/config.toml"
CODEX_HOME=$codex_actor set_codex_beads_actor
CODEX_HOME=$codex_actor set_codex_beads_actor
check_eq "adds Codex's BEADS_ACTOR once, in a new table" \
    $'model = "gpt-5"\n\n[shell_environment_policy.set]\nBEADS_ACTOR = "codex"' "$(cat "${codex_actor}/config.toml")"
if python3 -c 'import tomllib' 2>/dev/null; then
    check_eq "leaves valid TOML with Codex's BEADS_ACTOR" codex \
        "$(python3 -I -c 'import sys, tomllib; print(tomllib.load(open(sys.argv[1], "rb"))["shell_environment_policy"]["set"]["BEADS_ACTOR"])' \
            "${codex_actor}/config.toml")"
fi
printf '[shell_environment_policy.set]\nFOO = "1"\n\n[mcp_servers.context7]\nurl = "u"\n' >"${codex_actor}/config.toml"
chmod 0600 "${codex_actor}/config.toml"
CODEX_HOME=$codex_actor set_codex_beads_actor
check_eq "adds Codex's BEADS_ACTOR to the table there is" \
    $'[shell_environment_policy.set]\nBEADS_ACTOR = "codex"\nFOO = "1"\n\n[mcp_servers.context7]\nurl = "u"' \
    "$(cat "${codex_actor}/config.toml")"
check_eq "keeps Codex's config's permissions" 600 "$(stat -c %a "${codex_actor}/config.toml")"
printf '[shell_environment_policy.set]\nBEADS_ACTOR = "me"\n' >"${codex_actor}/config.toml"
CODEX_HOME=$codex_actor set_codex_beads_actor
check_eq "keeps a BEADS_ACTOR set for Codex" $'[shell_environment_policy.set]\nBEADS_ACTOR = "me"' \
    "$(cat "${codex_actor}/config.toml")"
printf '[shell_environment_policy]\nset = { FOO = "1" }\n' >"${codex_actor}/config.toml"
CODEX_HOME=$codex_actor set_codex_beads_actor 2>/dev/null
check_eq "refuses a set in another form" 1 "$?"
check_eq "and leaves it as it is" $'[shell_environment_policy]\nset = { FOO = "1" }' "$(cat "${codex_actor}/config.toml")"

if command -v jq >/dev/null 2>&1; then
    printf '%s\n' '{"hooks":{"SessionStart":[{"matcher":"","hooks":[{"type":"command","command":"bd prime --hook-json"}]}]}}' \
        >"${TMP}/bd_hooks.json"
    printf '%s\n' '{"model":"opus","hooks":{
        "PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"other-tool hook"}]}],
        "SessionStart":[{"matcher":"","hooks":[{"type":"command","command":"bd prime"}]},
                        {"matcher":"","hooks":[{"type":"command","command":"echo hi"}]}],
        "Stop":[{"hooks":[{"type":"command","command":"/home/agent/.local/bin/bd sync"}]}]}}' >"${TMP}/settings.json"
    merged=$(merge_beads_hooks "${TMP}/bd_hooks.json" <"${TMP}/settings.json")
    check_eq "keeps the other settings" opus "$(jq -r .model <<<"$merged")"
    check_eq "keeps other tools' hooks" "other-tool hook" "$(jq -r '.hooks.PreToolUse[0].hooks[0].command' <<<"$merged")"
    check_eq "replaces hooks that ran bd with bd's current ones" "echo hi|bd prime --hook-json" \
        "$(jq -r '[.hooks.SessionStart[].hooks[].command] | join("|")' <<<"$merged")"
    check_eq "drops events left without hooks" null "$(jq -c .hooks.Stop <<<"$merged")"
    check_eq "adds bd's hooks once however often it runs" 1 \
        "$(merge_beads_hooks "${TMP}/bd_hooks.json" <<<"$merged" | jq '[.hooks[][].hooks[] | select(.command | test("bd "))] | length')"
    check_eq "adds bd's hooks to a file without hooks" "bd prime --hook-json" \
        "$(echo '{}' | merge_beads_hooks "${TMP}/bd_hooks.json" | jq -r '.hooks.SessionStart[0].hooks[0].command')"
    chmod 0600 "${TMP}/settings.json"
    add_beads_hooks "${TMP}/settings.json" "${TMP}/bd_hooks.json"
    check_eq "keeps the hooks file's permissions" 600 "$(stat -c %a "${TMP}/settings.json")"
    add_beads_hooks "${TMP}/new_hooks.json" "${TMP}/bd_hooks.json"
    check_eq "creates a missing hooks file" "bd prime --hook-json" \
        "$(jq -r '.hooks.SessionStart[0].hooks[0].command' "${TMP}/new_hooks.json")"
    printf '%s\n' '{"env":{"BEADS_ACTOR":"me"}}' >"${TMP}/actor_settings.json"
    set_claude_beads_actor "${TMP}/actor_settings.json"
    check_eq "keeps a BEADS_ACTOR set for Claude Code" me "$(jq -r .env.BEADS_ACTOR "${TMP}/actor_settings.json")"

    # A stand-in for bd that writes what `bd setup` 1.3.4 writes, where it
    # writes it: Claude Code's section into CLAUDE.md in the current folder.
    beads_stubs="${TMP}/beads_stubs"
    mkdir -p "$beads_stubs"
    cat >"${beads_stubs}/bd" <<'EOF'
#!/bin/sh
printf '%s|%s\n' "$HOME" "$*" >>"$BD_LOG"
section='<!-- BEGIN BEADS INTEGRATION v:1 -->
## Beads
<!-- END BEADS INTEGRATION -->'
case "$*" in
    "setup claude --global")
        mkdir -p "$HOME/.claude"
        printf '%s\n' '{"hooks":{"SessionStart":[{"matcher":"","hooks":[{"type":"command","command":"bd prime --hook-json"}]}]}}' \
            >"$HOME/.claude/settings.json"
        printf '# Project\n%s\n' "$section" >CLAUDE.md
        ;;
    "setup codex --global")
        mkdir -p "$HOME/.codex" "$HOME/.agents/skills/beads"
        printf '%s\n' '{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"bd codex-hook SessionStart"}]}]}}' \
            >"$HOME/.codex/hooks.json"
        printf 'skill\n' >"$HOME/.agents/skills/beads/SKILL.md"
        printf '%s\n' "$section" >>"$HOME/.codex/AGENTS.md"
        ;;
esac
EOF
    chmod +x "${beads_stubs}/bd"
    for agent_command in opencode pi; do
        printf '#!/bin/sh\nexit 0\n' >"${beads_stubs}/${agent_command}"
        chmod +x "${beads_stubs}/${agent_command}"
    done
    beads_home="${TMP}/beads_home"
    mkdir -p "${beads_home}/.claude" "${beads_home}/.codex"
    printf 'notes\n' >"${beads_home}/AGENTS.md"
    ln -s ../AGENTS.md "${beads_home}/.codex/AGENTS.md"
    printf '@~/AGENTS.md\n' >"${beads_home}/.claude/CLAUDE.md"
    printf '%s\n' '{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"other-tool hook"}]}]}}' \
        >"${beads_home}/.claude/settings.json"
    # Copies of the Beads skill that earlier runs gave OpenCode and Pi, next to
    # a skill of the user's.
    for skills in "${beads_home}/.config/opencode/skills" "${beads_home}/.pi/agent/skills"; do
        mkdir -p "${skills}/beads" "${skills}/mine"
        printf 'old skill\n' >"${skills}/beads/SKILL.md"
        printf 'mine\n' >"${skills}/mine/SKILL.md"
    done
    export BD_LOG="${TMP}/bd.log"
    beads_status=""
    for _ in 1 2; do
        (
            HOME=$beads_home
            PATH="${beads_stubs}:${stubs}:/usr/bin:/bin"
            unset CODEX_HOME XDG_CONFIG_HOME XDG_DATA_HOME XDG_STATE_HOME XDG_CACHE_HOME
            TOOLS_WORK_DIR=$(mktemp -d -p "$TMP")
            cd "$HOME" && hook_beads >/dev/null 2>&1
        )
        beads_status+="$? "
    done
    check_eq "installs Beads for Claude Code, Codex, OpenCode and Pi, twice" "0 0 " "$beads_status"
    check_eq "turns off bd's usage metrics in the agent's home first" "${beads_home}|metrics off" "$(head -n 1 "$BD_LOG")"
    check_eq "turns them off in the scratch home before bd setup runs there" "metrics off" \
        "$(grep -v "^${beads_home}|" "$BD_LOG" | head -n 1 | cut -d'|' -f2)"
    check_not "leaves no CLAUDE.md in the agent's home" test -e "${beads_home}/CLAUDE.md"
    check_eq "keeps another tool's hook" "other-tool hook" \
        "$(jq -r '.hooks.PreToolUse[0].hooks[0].command' "${beads_home}/.claude/settings.json")"
    check_eq "adds bd's SessionStart hook for Claude Code once" "bd prime --hook-json" \
        "$(jq -r '[.hooks.SessionStart[].hooks[].command] | join("|")' "${beads_home}/.claude/settings.json")"
    check_eq "adds nothing to Claude Code's instructions" "@~/AGENTS.md" "$(cat "${beads_home}/.claude/CLAUDE.md")"
    check_not "writes no BEADS.md" test -e "${beads_home}/.claude/BEADS.md"
    check "keeps ~/.codex/AGENTS.md a link" test -L "${beads_home}/.codex/AGENTS.md"
    check_eq "adds nothing to the agents' notes" notes "$(cat "${beads_home}/AGENTS.md")"
    check_eq "adds bd's hooks for Codex once" "bd codex-hook SessionStart" \
        "$(jq -r '[.hooks.SessionStart[].hooks[].command] | join("|")' "${beads_home}/.codex/hooks.json")"
    check_eq "installs bd's Beads skill for Codex, OpenCode and Pi in ~/.agents/skills" skill \
        "$(cat "${beads_home}/.agents/skills/beads/SKILL.md")"
    check "installs the same skill for Claude Code" \
        cmp -s "${beads_home}/.agents/skills/beads/SKILL.md" "${beads_home}/.claude/skills/beads/SKILL.md"
    check_not "removes the copy an earlier run gave OpenCode" test -e "${beads_home}/.config/opencode/skills/beads"
    check_not "removes the copy an earlier run gave Pi, which collided with the shared one" \
        test -e "${beads_home}/.pi/agent/skills/beads"
    check "keeps the user's own OpenCode skill" test -f "${beads_home}/.config/opencode/skills/mine/SKILL.md"
    check "keeps the user's own Pi skill" test -f "${beads_home}/.pi/agent/skills/mine/SKILL.md"
    check_eq "names Claude Code claude in bd" claude "$(jq -r .env.BEADS_ACTOR "${beads_home}/.claude/settings.json")"
    check_eq "names Codex codex in bd, once" 1 "$(grep -cxF 'BEADS_ACTOR = "codex"' "${beads_home}/.codex/config.toml")"
    export BD_LOG="${TMP}/bd_opencode.log"
    only_opencode_home="${TMP}/beads_opencode_home"
    mkdir -p "$only_opencode_home"
    (
        HOME=$only_opencode_home
        PATH="${beads_stubs}:/usr/bin:/bin"
        unset CODEX_HOME XDG_CONFIG_HOME XDG_DATA_HOME XDG_STATE_HOME XDG_CACHE_HOME
        TOOLS_WORK_DIR=$(mktemp -d -p "$TMP")
        cd "$HOME" && hook_beads >/dev/null 2>&1
    )
    only_opencode_status=$?
    check_eq "installs the Beads skill when only OpenCode and Pi are installed" 0 "$only_opencode_status"
    check "OpenCode and Pi receive the Beads skill without Claude Code or Codex" \
        test -f "${only_opencode_home}/.agents/skills/beads/SKILL.md"
    check_not "gives Claude Code no skill when it isn't installed" test -e "${only_opencode_home}/.claude/skills"
    unset BD_LOG
else
    echo "skip jq is not installed"
fi

echo
if ((FAILURES > 0)); then
    echo "${FAILURES} of ${TESTS} checks failed."
    exit 1
fi
echo "All ${TESTS} checks passed."
