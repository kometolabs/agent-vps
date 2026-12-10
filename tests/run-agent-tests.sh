#!/usr/bin/env bash
#
# Regression checks for setup-agent-server.sh. Runs as a regular user, needs no
# network and changes nothing outside a temporary directory. The checks for
# harden.sh itself live in tests/run-tests.sh.
#
# Usage: bash tests/run-agent-tests.sh
#

set -uo pipefail

ROOT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SCRIPT="${ROOT_DIR}/setup-agent-server.sh"
HARDEN="${ROOT_DIR}/harden.sh"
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
if command -v shellcheck >/dev/null 2>&1; then
    check "shellcheck passes" shellcheck -x "$SCRIPT" "${BASH_SOURCE[0]}"
else
    echo "skip shellcheck is not installed"
fi
check_eq "setup-agent-server.sh ends with the main guard" "fi" "$(tail -n 1 "$SCRIPT")"

# Function names defined by a script when sourced on its own.
list_functions() {
    env -i PATH="$PATH" bash -c "$1=1 source '$2' >/dev/null 2>&1; declare -F" | awk '{ print $3 }' | sort
}
clashes=$(comm -12 <(list_functions HARDEN_SOURCE_ONLY "$HARDEN") <(list_functions AGENT_SOURCE_ONLY "$SCRIPT") | paste -sd' ' -)
check_eq "no function shares a name with harden.sh, which is loaded on top" "" "$clashes"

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

echo
if ((FAILURES > 0)); then
    echo "${FAILURES} of ${TESTS} checks failed."
    exit 1
fi
echo "All ${TESTS} checks passed."
