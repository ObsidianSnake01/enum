#!/usr/bin/env bash
set -Eeuo pipefail
IFS=$'\n\t'

(( $# >= 1 )) || { printf 'Usage: dispatch.sh SCRIPT [ARGS...]\n' >&2; exit 2; }
script=$1
shift
case $script in
  NetBIOS) ps_script=network/NetBIOS.ps1 ;;
  SNMP) ps_script=network/SNMP.ps1 ;;
  enumerate_machine) ps_script=local/enumerate_machine.ps1 ;;
  enumerate_website) ps_script=web/enumerate_website.ps1 ;;
  *) printf 'Unknown script: %s\n' "$script" >&2; exit 2 ;;
esac

ps_args=()
while (( $# )); do
  case $1 in
    -h|--help) ps_args+=(-Help) ;;
    --timeout) (( $# >= 2 )) || { printf '%s\n' '--timeout needs a value' >&2; exit 2; }; ps_args+=(-TimeoutSeconds "$2"); shift ;;
    --version) (( $# >= 2 )) || { printf '%s\n' '--version needs a value' >&2; exit 2; }; ps_args+=(-Version "$2"); shift ;;
    --mode) (( $# >= 2 )) || { printf '%s\n' '--mode needs a value' >&2; exit 2; }; ps_args+=(-Mode "$2"); shift ;;
    --max-pages) (( $# >= 2 )) || { printf '%s\n' '--max-pages needs a value' >&2; exit 2; }; ps_args+=(-MaxPages "$2"); shift ;;
    --max-requests) (( $# >= 2 )) || { printf '%s\n' '--max-requests needs a value' >&2; exit 2; }; ps_args+=(-MaxRequests "$2"); shift ;;
    --report-path) (( $# >= 2 )) || { printf '%s\n' '--report-path needs a value' >&2; exit 2; }; ps_args+=(-ReportPath "$2"); shift ;;
    --compare-to) (( $# >= 2 )) || { printf '%s\n' '--compare-to needs a value' >&2; exit 2; }; ps_args+=(-CompareTo "$2"); shift ;;
    --no-path-checks) ps_args+=(-NoPathChecks) ;;
    --username) printf '%s\n' 'Windows uses the current Windows account for SMB. Connect to the host first if different credentials are needed.' >&2; exit 2 ;;
    --) shift; ps_args+=("$@"); break ;;
    *) ps_args+=("$1") ;;
  esac
  shift
done

if command -v pwsh.exe >/dev/null 2>&1; then
  powershell=pwsh.exe
elif command -v powershell.exe >/dev/null 2>&1; then
  powershell=powershell.exe
else
  printf '%s\n' 'PowerShell was not found. Run the matching .ps1 script directly.' >&2
  exit 127
fi
script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
exec "$powershell" -NoProfile -ExecutionPolicy Bypass -File "$script_dir/$ps_script" "${ps_args[@]}"
