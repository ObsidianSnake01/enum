#!/usr/bin/env bash
# Run the portable website inventory tool from Bash.
set -Eeuo pipefail
script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
command -v python3 >/dev/null || { printf '%s\n' 'python3 is required for website crawl and report output.' >&2; exit 127; }
exec python3 "$script_dir/enumerate_website.py" "$@"
