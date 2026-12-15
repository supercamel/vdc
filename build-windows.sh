#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")"
VDC_MAKENSIS=$(command -v makensis)
export VDC_MAKENSIS
export PATH="$PWD/tools/windows:$PATH"
exec sqgipkg3 build --platform windows --arch x86_64 "$@"
