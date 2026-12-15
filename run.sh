#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")"

# Always use this checkout's scripts and assets, even with an AppImage running.
export SQGI_APP_SHARE="$PWD"
export VDC_DEV=1
# Some distribution builds install an older SQGI without relative imports.
case "$(command -v sqgi || true)" in
  ""|/bin/sqgi|/usr/bin/sqgi)
    if [[ -x /usr/local/bin/sqgi ]]; then
        export PATH="/usr/local/bin:$PATH"
    fi
    ;;
esac
if ! command -v sqgi >/dev/null; then
    echo "VDC needs sqgi on PATH to run from source." >&2
    exit 1
fi

# The packaged launchers already have the media library and typelib.
# Cache one native build per source checkout and architecture.
build_dir="${XDG_CACHE_HOME:-$HOME/.cache}/vdc/$(uname -m)/$(printf %s "$PWD" | sha256sum | cut -c1-16)"
for source in native/{CMakeLists.txt,*.cmake,*.gir,*.c,*.h}; do
    if [[ ! -f "$build_dir/libvdc.so" || ! -f "$build_dir/dave/lib/libdave.so" ||
          ! -f "$build_dir/Vdc-1.0.typelib" || "$source" -nt "$build_dir/.complete" ]]; then
        if cmake -S native -B "$build_dir" -DCMAKE_BUILD_TYPE=Release &&
           cmake --build "$build_dir" --parallel 3; then
            touch "$build_dir/.complete"
        else
            echo "VDC media build failed. See docs/development.md for build dependencies." >&2
            exit 1
        fi
        break
    fi
done
export VDC_NATIVE_DIR="$build_dir"
exec sqgi "$PWD/src/main.nut" "$@"
