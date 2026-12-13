#!/usr/bin/env bash
# Read selected SNMP inventory OIDs from one authorized host.
set -Eeuo pipefail
IFS=$'\n\t'
usage() { printf 'Usage: %s [--version 1|2c] [TARGET]\n' "${0##*/}"; }
die() { printf 'error: %s\n' "$*" >&2; exit 2; }
version=2c
target=""
while (($#)); do
  case $1 in
    -h|--help) usage; exit 0 ;;
    --version) (($# >= 2)) || die '--version needs a value'; version=$2; shift ;;
    --) shift; (($# <= 1)) || die 'provide only one target'; target=${1:-}; break ;;
    -*) die "unknown option: $1" ;;
    *) [[ -z $target ]] || die 'provide only one target'; target=$1 ;;
  esac
  shift
done
[[ $version == 1 || $version == 2c ]] || die 'supported versions are 1 and 2c'
if [[ -z $target ]]; then read -r -p 'Target IP or hostname (authorized systems only): ' target; fi
[[ -n $target && $target != -* && $target != */* && $target != *[[:space:]]* ]] || die 'invalid target'
command -v snmpwalk >/dev/null || die 'required command not found: snmpwalk (Net-SNMP)'
read -r -s -p 'Read-only SNMP community (input hidden): ' community
printf '\n'
[[ -n $community && $community != *[[:space:]]* ]] || die 'community must be nonempty and contain no whitespace'
umask 077
config_dir=$(mktemp -d)
cleanup() {
  rm -f -- "$config_dir/snmp.conf"
  rmdir -- "$config_dir" 2>/dev/null || true
}
trap cleanup EXIT
printf '[snmp]\ndefCommunity %s\ndefVersion %s\n' "$community" "$version" >"$config_dir/snmp.conf"
export SNMPCONFPATH=$config_dir
failed=0
walk() {
  local label=$1 oid=$2
  printf '\n== %s ==\n' "$label"
  if ! snmpwalk -v "$version" -t 3 -r 1 "$target" "$oid"; then
    printf 'Query failed; the agent may deny this OID or be unreachable.\n' >&2
    failed=1
  fi
}
walk 'System name' '.1.3.6.1.2.1.1.5.0'
walk 'System description' '.1.3.6.1.2.1.1.1.0'
walk 'System uptime' '.1.3.6.1.2.1.1.3.0'
walk 'Network interfaces' '.1.3.6.1.2.1.2.2.1.2'
walk 'IP address table' '.1.3.6.1.2.1.4.20.1.1'
walk 'Host resources (when supported)' '.1.3.6.1.2.1.25.1'
exit "$failed"
