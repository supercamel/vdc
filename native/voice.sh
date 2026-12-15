#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
python=/usr/bin/python3
if [[ ! -x "$python" ]]; then
    echo '{"error":"Voice requires system Python 3.11 or newer."}'
    exit 1
fi
# A mounted AppImage is read-only and exports its own GTK library paths.
if [[ -n "${APPDIR:-}" ]]; then
    unset LD_LIBRARY_PATH GI_TYPELIB_PATH GST_PLUGIN_PATH GST_PLUGIN_PATH_1_0
    unset GST_PLUGIN_SYSTEM_PATH GST_PLUGIN_SYSTEM_PATH_1_0 GST_PLUGIN_SCANNER GST_REGISTRY
    unset GIO_MODULE_DIR GIO_EXTRA_MODULES GSETTINGS_SCHEMA_DIR
    base="${XDG_CACHE_HOME:-$HOME/.cache}/pisschord"
else
    base="$PWD/build"
fi
version="$("$python" -c 'import sys; print("%d%d" % sys.version_info[:2])')"
deps="$base/$(uname -m)/voice-py$version"
export PYTHONPATH="$deps"
export PYTHONNOUSERSITE=1
if [[ ! -d "$deps/davey-0.2.1.dist-info" ]]; then
    echo '{"status":"Installing voice encryption…"}'
    if ! "$python" -m pip install --disable-pip-version-check --only-binary=:all: --no-deps \
        --target "$deps" --upgrade davey==0.2.1 >&2; then
        echo '{"error":"Voice setup failed. Check pip and internet access."}'
        exit 1
    fi
fi
exec "$python" -B native/voice.py
