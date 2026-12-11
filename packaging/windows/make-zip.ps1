# =============================================================================
# make-zip.ps1 — The Windows receiver for people without Visual Studio
# =============================================================================
# In "x64 Native Tools Command Prompt for VS" (for a 64-bit build), from the
# repository folder (the one with packaging\ and windows-receiver\ in it):
#
#   powershell -ExecutionPolicy Bypass -File packaging\windows\make-zip.ps1
#
# Plain PowerShell has no C++ compiler set up: the script says so and stops.
# A build folder set up from another prompt (the 32-bit "Developer Command
# Prompt") keeps that prompt's compiler: it is made afresh.
# → dist\ExternalDisplayReceiver-<version>-win64.zip: a folder with the .exe and
# the install guide (docs/INSTALL.md). It builds Release in its own folder
# (windows-receiver\build-release), so none of your pairing files end up in it.
# The C++ runtime is linked into the .exe: nothing else needs installing.
# =============================================================================
$ErrorActionPreference = 'Stop'
# A Visual Studio command prompt sets these; without them the compiler finds no headers
if (-not $env:VCINSTALLDIR -or -not $env:INCLUDE) {
    throw 'Run this in the "x64 Native Tools Command Prompt for VS" (Start menu): plain PowerShell or cmd has no C++ compiler set up.'
}
$root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$src = Join-Path $root 'windows-receiver'
$build = Join-Path $src 'build-release'

# The build folder remembers the compiler it was set up with: from another
# prompt (another target), it starts afresh
$target = if ($env:VSCMD_ARG_TGT_ARCH) { $env:VSCMD_ARG_TGT_ARCH } else { 'unknown' }
$stamp = Join-Path $build 'made-for.txt'
if ((Test-Path $build) -and (-not (Test-Path $stamp) -or (Get-Content $stamp -Raw).Trim() -ne $target)) {
    Write-Host "The build folder was set up from another prompt: starting it afresh for $target"
    Remove-Item -Recurse -Force $build
}

cmake -S $src -B $build -DCMAKE_BUILD_TYPE=Release
if ($LASTEXITCODE -ne 0) { throw 'CMake could not configure the build (is this a Visual Studio command prompt?)' }
Set-Content -Path $stamp -Value $target
cmake --build $build --config Release
if ($LASTEXITCODE -ne 0) { throw 'The build failed (see above)' }
$exe = Join-Path $build 'ExternalDisplayReceiver.exe'
if (-not (Test-Path $exe)) { throw "No exe at $exe" }

# 64- or 32-bit: the machine field of the exe's PE header
$bytes = [IO.File]::ReadAllBytes($exe)
$machine = [BitConverter]::ToUInt16($bytes, [BitConverter]::ToInt32($bytes, 60) + 4)
$arch = switch ($machine) { 0x8664 { 'win64' } 0x14c { 'win32' } default { 'win-' + $machine.ToString('x') } }
if ($arch -ne 'win64') {
    Write-Warning "This is a $arch build. For 64-bit, run it in the x64 Native Tools Command Prompt."
}

$version = (Select-String -Path (Join-Path $src 'CMakeLists.txt') `
    -Pattern 'project\(ExternalDisplayReceiver VERSION ([0-9.]+)').Matches[0].Groups[1].Value
$name = "ExternalDisplayReceiver-$version-$arch"
$dist = Join-Path $root 'dist'
$stage = Join-Path $dist $name
if (Test-Path $stage) { Remove-Item -Recurse -Force $stage }
New-Item -ItemType Directory -Force $stage | Out-Null
Copy-Item $exe $stage
Copy-Item (Join-Path $root 'docs\INSTALL.md') (Join-Path $stage 'Read me first.txt')
$zip = Join-Path $dist "$name.zip"
Compress-Archive -Force -Path $stage -DestinationPath $zip
Remove-Item -Recurse -Force $stage
Write-Host "Done: $zip"
