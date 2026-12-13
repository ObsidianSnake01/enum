#!/usr/bin/env bash
# Collect a read-only inventory of the local Linux machine.
set -Eeuo pipefail
IFS=$'\n\t'
section() { printf '\n%s\n' '------------------------------------------------------------' "$1" '------------------------------------------------------------'; }
show() {
  local title=$1; shift
  section "$title"
  if command -v "$1" >/dev/null 2>&1; then "$@" 2>&1 || printf '[unavailable or denied]\n'; else printf '[not installed: %s]\n' "$1"; fi
}
section 'Host'
printf 'Hostname: '; hostname 2>/dev/null || printf '[unavailable]\n'
printf 'Collected: '; date -Is 2>/dev/null || date
section 'Operating system'
if [[ -r /etc/os-release ]]; then . /etc/os-release; printf '%s %s\n' "${PRETTY_NAME:-Linux}" "${VERSION_ID:-}"; else uname -srm; fi
show 'Kernel' uname -a
show 'Uptime' uptime -p
show 'CPU' lscpu
show 'Memory' free -h
section 'Local accounts (names only)'
if [[ -r /etc/passwd ]]; then cut -d: -f1 /etc/passwd; else printf '[permission denied]\n'; fi
section 'Installed package count'
if command -v dpkg-query >/dev/null 2>&1; then dpkg-query -f '${binary:Package}\n' -W 2>/dev/null | wc -l || printf '[unavailable or denied]\n'; else printf '[dpkg is not installed]\n'; fi
show 'Mounted filesystems' df -hT
if command -v ss >/dev/null 2>&1; then show 'Listening TCP/UDP sockets' ss -tulpen; elif command -v netstat >/dev/null 2>&1; then show 'Listening TCP/UDP sockets' netstat -tulpen; else section 'Listening sockets'; printf '[install iproute2 for ss]\n'; fi
show 'IPv4 routes' ip -4 route show
show 'IPv6 routes' ip -6 route show
section 'DNS resolver configuration'
if [[ -r /etc/resolv.conf ]]; then sed -E 's/^([[:space:]]*search[[:space:]]+).*/\1[redacted search domains]/' /etc/resolv.conf; else printf '[permission denied]\n'; fi
section 'Relevant running services'
if command -v systemctl >/dev/null 2>&1; then systemctl --no-pager --type=service --state=running 2>&1 | awk 'NR == 1 || /ssh|smb|nmb|snmp|mysql|maria|postgres|httpd|apache|nginx/ {print}' || true; else printf '[systemd unavailable]\n'; fi
printf '\nInventory complete. This script does not query remote hosts or databases.\n'
