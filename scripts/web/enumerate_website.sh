#!/usr/bin/env bash
# Check DNS, HTTP/TLS metadata, and standard public files for one authorized site.
set -Eeuo pipefail
IFS=$'\n\t'
usage() { printf 'Usage: %s [--timeout SECONDS] [--no-path-checks] URL\n' "${0##*/}"; }
die() { printf 'error: %s\n' "$*" >&2; exit 2; }
timeout=10
check_paths=true
url=""
while (($#)); do
  case $1 in
    -h|--help) usage; exit 0 ;;
    --timeout) (($# >= 2)) || die '--timeout needs a value'; timeout=$2; shift ;;
    --no-path-checks) check_paths=false ;;
    --) shift; (($# <= 1)) || die 'provide one URL'; url=${1:-}; break ;;
    -*) die "unknown option: $1" ;;
    *) [[ -z $url ]] || die 'provide one URL'; url=$1 ;;
  esac
  shift
done
[[ $timeout =~ ^[1-9][0-9]*$ ]] && ((timeout <= 60)) || die 'timeout must be 1-60 seconds'
[[ -n $url ]] || read -r -p 'Website URL (authorized site only): ' url
[[ $url =~ ^https?://[^/[:space:]]+(/[^[:space:]]*)?$ ]] || die 'URL must be http(s) and contain no whitespace or credentials'
host=${url#*://}; host=${host%%/*}; host=${host%%:*}
[[ -n $host && $host != -* && $host != *@* ]] || die 'invalid host or embedded credentials'
command -v curl >/dev/null || die 'required command not found: curl'
section() { printf '\n== %s ==\n' "$1"; }
section 'DNS addresses'
if command -v getent >/dev/null; then
  getent ahosts "$host" 2>&1 | awk '!seen[$1]++ {print $1}' || printf '[DNS lookup failed]\n'
elif command -v nslookup >/dev/null; then
  nslookup "$host" 2>&1 | awk '/^Address: / {print $2}' || printf '[DNS lookup failed]\n'
else
  printf '[install getent or nslookup for DNS results]\n'
fi
section 'HTTP response and security headers'
curl --silent --show-error --location --max-redirs 5 --connect-timeout "$timeout" --max-time "$timeout" --output /dev/null --dump-header - "$url" 2>&1 | awk 'BEGIN{IGNORECASE=1} /^HTTP\// || /^location:/ || /^server:/ || /^content-type:/ || /^strict-transport-security:/ || /^content-security-policy:/ || /^x-content-type-options:/ || /^x-frame-options:/ || /^referrer-policy:/ || /^permissions-policy:/ || /^alt-svc:/ {sub(/\r$/, ""); print}' || true
section 'TLS certificate'
if [[ $url == https://* ]] && command -v openssl >/dev/null; then
  if command -v timeout >/dev/null; then timeout "$timeout" openssl s_client -connect "$host:443" -servername "$host" </dev/null 2>/dev/null | openssl x509 -noout -subject -issuer -dates 2>&1 || printf '[TLS query failed]\n'; else printf '[timeout command unavailable]\n'; fi
else printf '[not HTTPS or openssl unavailable]\n'; fi
if $check_paths; then
  for path in /robots.txt /sitemap.xml /.well-known/security.txt; do
    section "Public metadata: $path"
    curl --silent --show-error --location --max-redirs 3 --connect-timeout "$timeout" --max-time "$timeout" --max-filesize 131072 --output - --write-out '\n[HTTP %{http_code}; %{size_download} bytes]\n' "${url%/}$path" 2>&1 | head -c 4096 || true
    printf '\n'
  done
fi
printf '\nWebsite inventory complete. No forms, brute-force checks, or vulnerability tests are performed.\n'
