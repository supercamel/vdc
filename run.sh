#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")"

# Always use this checkout's scripts and assets, even with an AppImage running.
export SQGI_APP_SHARE="$PWD"
export VDC_DEV=1
if ! command -v sqgi >/dev/null; then
    if [[ -x /usr/local/bin/sqgi ]]; then
        export PATH="/usr/local/bin:$PATH"
    else
        echo "VDC needs sqgi on PATH to run from source." >&2
        exit 1
    fi
fi

exec sqgi "$PWD/src/main.nut" "$@"
