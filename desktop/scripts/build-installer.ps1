<#
.SYNOPSIS
  Build the Rundock desktop installers (NSIS .exe and MSI) with the engine bundled.

.DESCRIPTION
  1. Builds a release rundock.exe from a temporary copy of the repo (so a running
     engine's rundock.exe in the checkout is never locked or replaced).
  2. Stages it at desktop/src-tauri/engine/rundock.exe (a Tauri bundle resource).
  3. Installs the frontend dependencies and runs `cargo tauri build`.

  Output: desktop/src-tauri/target/release/bundle/{nsis,msi}/
#>
[CmdletBinding()]
param(
  [switch]$SkipEngine,
  [string]$Bundles = "nsis,msi"
)
$ErrorActionPreference = "Stop"
$env:PATH = [Environment]::GetEnvironmentVariable("Path", "Machine") + ";" + [Environment]::GetEnvironmentVariable("Path", "User")

$desktop = Split-Path -Parent $PSScriptRoot
$repo = Split-Path -Parent $desktop
$stage = Join-Path $desktop "src-tauri\engine"
New-Item -ItemType Directory -Force -Path $stage | Out-Null

if (-not $SkipEngine) {
  $tmp = Join-Path $env:TEMP "rundock-engine-release"
  if (Test-Path $tmp) { Remove-Item -Recurse -Force $tmp }
  New-Item -ItemType Directory -Force -Path $tmp | Out-Null
  & robocopy $repo $tmp /E /NFL /NDL /NJH /NJS /NP /XD .git .dub desktop node_modules /XF *.exe *.pdb *.lib *.obj | Out-Null
  if ($LASTEXITCODE -ge 8) { throw "robocopy failed ($LASTEXITCODE)" }
  # dub.sdl names sibling checkouts by relative path (shell-colorizer lives at
  # ../../dlang-supplemental/shell-colorizer in the hive); point them at the real folders.
  $sdl = Join-Path $tmp "dub.sdl"
  $sdlText = [IO.File]::ReadAllText($sdl)
  $sdlText = [regex]::Replace($sdlText, 'path="([^"]+)"', {
      param($m)
      $abs = [IO.Path]::GetFullPath((Join-Path $repo $m.Groups[1].Value))
      if (-not (Test-Path $abs)) { throw "dub.sdl path dependency not found: $abs" }
      'path="' + ($abs -replace '\\', '/') + '"'
    })
  [IO.File]::WriteAllText($sdl, $sdlText, [Text.UTF8Encoding]::new($false))
  # dub.selections.json may pin path dependencies relative to the checkout; make them absolute.
  $sel = Join-Path $tmp "dub.selections.json"
  if (Test-Path $sel) {
    $json = [IO.File]::ReadAllText($sel)
    $json = [regex]::Replace($json, '"path"\s*:\s*"([^"]+)"', {
        param($m)
        $abs = [IO.Path]::GetFullPath((Join-Path $repo $m.Groups[1].Value)) -replace '\\', '/'
        '"path":"' + $abs + '"'
      })
    [IO.File]::WriteAllText($sel, $json, [Text.UTF8Encoding]::new($false))
  }
  Push-Location $tmp
  try {
    & dub build -b release --compiler=ldc2
    if ($LASTEXITCODE -ne 0) { throw "dub build -b release failed" }
  } finally { Pop-Location }
  Copy-Item -Force (Join-Path $tmp "rundock.exe") (Join-Path $stage "rundock.exe")
  Write-Host "Staged engine: $(Join-Path $stage 'rundock.exe')"
}
if (-not (Test-Path (Join-Path $stage "rundock.exe"))) { throw "No staged engine at $stage\rundock.exe" }

Push-Location $desktop
try {
  & pnpm.cmd install
  if ($LASTEXITCODE -ne 0) { throw "pnpm install failed" }
  & cargo tauri build --bundles $Bundles
  if ($LASTEXITCODE -ne 0) { throw "cargo tauri build failed" }
} finally { Pop-Location }

Get-ChildItem (Join-Path $desktop "src-tauri\target\release\bundle") -Recurse -Include *.exe, *.msi |
  ForEach-Object { Write-Host "Built: $($_.FullName)" }
