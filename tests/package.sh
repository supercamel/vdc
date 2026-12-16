#!/usr/bin/env bash
# Run the AppImage's launcher environment with a headless test entry point.
set -euo pipefail
app_dir="$1"
export APPDIR="$app_dir"
export VDC_TEST_TONE=1
export HOME
HOME="$(mktemp -d)"
trap 'rm -rf -- "$HOME"' EXIT
unset GST_PLUGIN_PATH GST_PLUGIN_PATH_1_0 GI_TYPELIB_PATH LD_LIBRARY_PATH XDG_CACHE_HOME
sed '/^exec .*main.cnut/,$d' "$app_dir/AppRun" > "$HOME/env.sh"
source "$HOME/env.sh"
"$app_dir/usr/bin/sqgi" tests/media.nut | tee "$HOME/test.log"
grep -Fxq 'Media package passed' "$HOME/test.log"
GTK_A11Y=none GSK_RENDERER=cairo xvfb-run -a "$app_dir/usr/bin/sqgi" tests/video.nut
