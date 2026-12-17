# Building and testing VDC

## Running

On Linux, run the checkout directly with the installed SQGI runtime.
VDC keeps the existing Pisschord profile, database and cache directories.
Close any running copy of either app first. Your settings, layout and
drafts carry over. The old `PISSCHORD_AUDIO_STATS` environment variable still works.

```bash
./run.sh
```

Look for **VDC (source)** in the window title. Restart the script after
editing the source. You can skip building an AppImage during development.

The script uses GTK 4, Libadwaita, libsoup 3, GStreamer and SQLite. The bundled
`sqsql` bindings use `g-ir-compiler` on first launch. The launcher also builds
the Vdc introspection module once per checkout and rebuilds it when it changes.
CMake downloads a checksum-pinned [Discord libdave](https://github.com/discord/libdave/releases/tag/v1.3.0) archive during the build.

For source builds on Ubuntu 24.04 with SQGI already installed, run

```bash
sudo apt install build-essential cmake pkg-config gobject-introspection \
  libsodium-dev libportal-dev libgdk-pixbuf-2.0-dev libgstreamer1.0-dev \
  libgstreamer-plugins-base1.0-dev gstreamer1.0-plugins-base \
  gstreamer1.0-plugins-good gstreamer1.0-plugins-bad gstreamer1.0-libav \
  gstreamer1.0-pulseaudio gstreamer1.0-pipewire gstreamer1.0-gl \
  libgtk-4-media-gstreamer
```

SQGI runs the voice gateway, controls and tray workers. The C module in
`native/` exposes GStreamer pipelines, DAVE, UDP transport and platform APIs
through GObject Introspection. The installers contain the compiled module,
typelib and runtime libraries. They never run CMake or pip.

### Building Linux AppImages

Run `sqgipkg3 build` for both Linux architectures, or
`sqgipkg3 build --arch aarch64` for ARM64 only. The outputs are
`dist-linux-x86_64/VDC.AppImage` and `dist-linux-aarch64/VDC.AppImage`.

To check the x86-64 AppImage's launcher, tray icon and menu in a temporary
profile, install `xvfb`, `xauth`, `dbus-daemon` and `python3-gi`, then run

```bash
/usr/bin/python3 -B tests/tray.py --appimage dist-linux-x86_64/VDC.AppImage
```

Packaged builds use the compiled SQLite bindings from the Ooblerg `sqsql`
package. Keep the `.gir` files in the source tree only. Shipping them beside
the scripts makes `sqsql` look for `g-ir-compiler` on the user's machine.

If you see `Ooblerg dependency not found: sqsql`, the cached package catalogue
may predate `sqsql`. Each architecture has its own catalogue. Refresh both
once, then retry the normal build.

```bash
sqgipkg3 packages --platform linux --arch x86_64 --refresh > /dev/null
sqgipkg3 packages --platform linux --arch aarch64 --refresh > /dev/null
sqgipkg3 build
```

### Building the Windows installer

Run `./build-windows.sh` to create
`dist-windows-x86_64/VDC-Setup.exe`. The Windows build also compiles the
Opus and VP8 GStreamer plugins against the packaged SDK. It builds GTK's
GStreamer media backend from the checksum-pinned GTK 4.14.5 sources with
a CPU video sink for the Windows SDK. The installer places the module in
`lib/gtk-4.0/4.0.0/media` so GTK can discover it. The script filters
unused Python DLLs and GStreamer debugger helpers from the generated NSIS
file before the packager calculates the installer checksum.

### Releases

Push a version tag such as `v0.1.5` matching the version in `sqgipkg.json`.
The [release workflow](../.github/workflows/release.yml) builds both Linux
AppImages and the Windows installer. It publishes them together after all
three builds and the package tests pass. A manual run produces test artifacts without publishing.

## Offline tests

Run from the project root. The GTK test uses a private headless Weston display
on Linux and treats GTK warnings and criticals as failures. The two test fixtures for the tray and media
gateways use Ubuntu’s `python3-gi`, `python3-websockets` and
`python3-cryptography` packages. These fixtures stay outside the installers.
The media test connects two SQGI clients to a local server and checks
encrypted audio and video in both directions with synthetic inputs and silent output.

```bash
cmake -S native -B build/media -DCMAKE_BUILD_TYPE=Release
cmake --build build/media
export GI_TYPELIB_PATH="$PWD/build/media:$GI_TYPELIB_PATH"
export LD_LIBRARY_PATH="$PWD/build/media:$PWD/build/media/dave/lib:$LD_LIBRARY_PATH"
sqgicheck --summary src/main.nut src/workers/{voice,tray}.nut
VDC_TEST_TONE=1 sqgi tests/media.nut
sqgi tests/permissions.nut
sqgi tests/members.nut
sqgi tests/servers.nut
sqgi tests/roster.nut
sqgi tests/gifs.nut
/usr/bin/python3 -B tests/tray.py
sqgi tests/headless.nut
GTK_A11Y=none GSK_RENDERER=cairo xvfb-run -a sqgi tests/video.nut
sqgi tests/voice.nut
/usr/bin/python3 -B tests/voice_media.py
```

The headless suite includes the background editor and offline translation
tests. Both desktop package tests play an H.264 clip with silent AAC audio
through the chat's Play button and check for rendered frames. To regenerate
the test pattern in a fresh directory, run

```bash
ffmpeg -f lavfi -i 'testsrc2=size=96x64:rate=12:duration=3' \
  -f lavfi -i 'anullsrc=r=44100:cl=mono' -shortest -c:v libx264 \
  -crf 33 -pix_fmt yuv420p -c:a aac -movflags +faststart clip.mp4
```

## Static Analysis

```bash
sqgicheck src/main.nut
```
