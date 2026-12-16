# Exercise the installed copy using only its bundled runtime and Windows.
$ErrorActionPreference = 'Stop'
$setup = Start-Process -FilePath ".\VDC-Setup.exe" -ArgumentList '/S' -Wait -PassThru
if ($setup.ExitCode -ne 0) { throw 'VDC setup failed' }
$root = "$env:LOCALAPPDATA\VDC"
if (Get-ChildItem -Path $root -Recurse -Include python*.dll,*.py,*.pyc) {
    throw "Unexpected Python component in VDC"
}
$env:PATH = "$root\bin;$root\lib;$env:SystemRoot\system32;$env:SystemRoot"
$env:SQGI_APP_SHARE = "$root\share\sqgi\app"
$env:GI_TYPELIB_PATH = "$root\lib\girepository-1.0"
$env:GST_PLUGIN_SYSTEM_PATH_1_0 = "$root\lib\gstreamer-1.0"
$env:GST_PLUGIN_PATH = $env:GST_PLUGIN_SYSTEM_PATH_1_0
$env:GST_PLUGIN_SCANNER = "$root\libexec\gstreamer-1.0\gst-plugin-scanner.exe"
$env:GST_REGISTRY = "$env:TEMP\vdc-test-registry.bin"
$env:VDC_CODEC_DIR = "$root\bin"
$env:VDC_TEST_TONE = '1'
$output = & "$root\bin\sqgi.exe" "$PSScriptRoot\media.nut"
$output
if ($LASTEXITCODE -ne 0 -or $output -notcontains 'Media package passed') {
    throw 'Installed media test failed'
}
$env:GTK_PATH = "$root\lib\gtk-4.0"
$env:GSK_RENDERER = 'cairo'
# Decode the clip's AAC track without opening an audio device on the runner.
$env:GST_PLUGIN_FEATURE_RANK = 'fakeaudiosink:MAX'
$output = & "$root\bin\sqgi.exe" "$PSScriptRoot\video.nut"
$output
if ($LASTEXITCODE -ne 0 -or $output -notcontains 'MP4 playback passed') {
    throw 'Installed MP4 playback test failed'
}
