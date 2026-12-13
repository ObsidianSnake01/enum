#!/usr/bin/env bash
# List SMB shares and NetBIOS names on one authorized host.
set -Eeuo pipefail
IFS=$'\n\t'
usage() { printf 'Usage: %s [--timeout SECONDS] [--username USER] [TARGET]\n' "${0##*/}"; }
die() { printf 'error: %s\n' "$*" >&2; exit 2; }
timeout=8
username=""
target=""
while (($#)); do
  case $1 in
    -h|--help) usage; exit 0 ;;
    --timeout) (($# >= 2)) || die '--timeout needs a value'; timeout=$2; shift ;;
    --username) (($# >= 2)) || die '--username needs a value'; username=$2; shift ;;
    --) shift; (($# <= 1)) || die 'provide only one target'; target=${1:-}; break ;;
    -*) die "unknown option: $1" ;;
    *) [[ -z $target ]] || die 'provide only one target'; target=$1 ;;
  esac
  shift
done
[[ $timeout =~ ^[1-9][0-9]*$ ]] && ((timeout <= 120)) || die 'timeout must be 1-120 seconds'
if [[ -z $target ]]; then read -r -p 'Target IP or hostname (authorized systems only): ' target; fi
[[ -n $target && $target != -* && $target != */* && $target != *[[:space:]]* ]] || die 'invalid target'
for tool in smbclient nmblookup timeout; do command -v "$tool" >/dev/null || die "required command not found: $tool"; done
failures=0
printf '\n== SMB shares: %s ==\n' "$target"
smb_args=(-g -L "//$target")
if [[ -n $username ]]; then smb_args+=(-U "$username"); else smb_args+=(-N); fi
if timeout "${timeout}s" smbclient "${smb_args[@]}"; then :; else
  printf 'SMB listing failed; anonymous access may be disabled or the host may be unreachable.\n' >&2
  failures=$((failures + 1))
fi
printf '\n== NetBIOS name table: %s ==\n' "$target"
if timeout "${timeout}s" nmblookup -A "$target"; then :; else
  printf 'NetBIOS lookup failed; NetBIOS may be disabled or filtered.\n' >&2
  failures=$((failures + 1))
fi
((failures == 0)) || exit 1
