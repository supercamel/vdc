# Building and testing VDC

## Running

On Linux, run the checkout directly with the installed SQGI runtime.
VDC keeps the existing Pisschord profile, database and cache directories.
Close any running copy of either app first. Your settings, layout and
drafts carry over. The old `PISSCHORD_PYTHON` and `PISSCHORD_AUDIO_STATS`
environment variables still work.

```bash
./run.sh
```

Look for **VDC (source)** in the window title. Restart the script after
editing the source. You can skip building an AppImage during development.

The script uses GTK 4, Libadwaita, libsoup 3, GStreamer and SQLite. The bundled
`sqsql` bindings use `g-ir-compiler` on first launch.

### Building Linux AppImages

Run `sqgipkg3 build` for both Linux architectures, or
`sqgipkg3 build --arch aarch64` for ARM64 only. The outputs are
`dist-linux-x86_64/VDC.AppImage` and `dist-linux-aarch64/VDC.AppImage`.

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

Run `sqgipkg3 build --platform windows` to create
`dist-windows-x86_64/VDC-Setup.exe`. See [Windows media setup](guide.md#windows-x86-64-media-setup)
for the optional voice and video dependencies.

### Releases

Push a version tag such as `v0.1.0` matching the version in `sqgipkg.json`.
The [release workflow](../.github/workflows/release.yml) builds both Linux
AppImages and the Windows installer. It publishes them together after all
three jobs pass. A manual run produces test artifacts without publishing.

## Offline tests

Run from the project root. The GTK test uses a private headless Weston display
on Linux and treats GTK warnings and criticals as failures. The media test
requires the voice dependencies and `python3-cryptography`. It uses two local
peers, synthetic video and audio, and a silent decoder output. It checks
voice in both directions during camera selection and verifies that outgoing
speech resumes after silence.

```bash
sqgi tests/permissions.nut
sqgi tests/members.nut
sqgi tests/servers.nut
sqgi tests/roster.nut
sqgi tests/gifs.nut
/usr/bin/python3 -B tests/tray.py
sqgi tests/headless.nut
sqgi tests/voice.nut
/usr/bin/python3 -B tests/voice_media.py
```

## Static Analysis

```bash
sqgicheck src/main.nut
```
