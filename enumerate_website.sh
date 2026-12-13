#!/usr/bin/env bash
set -Eeuo pipefail
script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
case "$(uname -s)" in
  MINGW*|MSYS*|CYGWIN*) exec bash "$script_dir/scripts/windows/dispatch.sh" enumerate_website "$@" ;;
esac
exec bash "$script_dir/scripts/web/enumerate_website.sh" "$@"
