#!/usr/bin/env bash
set -Eeuo pipefail
script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
case "$(uname -s)" in
  MINGW*|MSYS*|CYGWIN*) exec bash "$script_dir/scripts/windows/dispatch.sh" enumerate_machine "$@" ;;
esac
exec bash "$script_dir/scripts/local/enumerate_machine.sh" "$@"
