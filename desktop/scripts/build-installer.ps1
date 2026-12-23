<#
.SYNOPSIS
  Build the Rundock desktop installers (NSIS .exe and MSI) with the engine bundled.

.DESCRIPTION
  1. Builds a release rundock.exe from a temporary copy of the repo (so a running
     engine's rundock.exe in the checkout is never locked or replaced).
  2. Stages it at desktop/src-tauri/engine/rundock.exe (a Tauri bundle resource).
  3. Stages the FreeCLI `osh-shim.exe` dispatcher next to the engine (from
     $env:OSH_SHIM_STUB or a sibling checkout of dev-centr/ibex-install-builder).
  4. Installs the frontend dependencies and runs `cargo tauri build`.
     The NSIS and MSI installers register `rundock` in the canonical shim
     directory and do not append the private install folder to PATH.

  Output: desktop/src-tauri/target/release/bundle/{nsis,msi}/
#>
[CmdletBinding()]
param(
  [switch]$SkipEngine,
  [string[]]$Bundles = @("nsis", "msi")
)
$ErrorActionPreference = "Stop"

function Read-RegistryPath([string]$Scope) {
  $machine = $Scope -eq "Machine"
  $hive = if ($machine) { [Microsoft.Win32.Registry]::LocalMachine } else { [Microsoft.Win32.Registry]::CurrentUser }
  $sub = if ($machine) { "SYSTEM\CurrentControlSet\Control\Session Manager\Environment" } else { "Environment" }
  $key = $hive.OpenSubKey($sub, $false)
  if (-not $key) { return "" }
  try {
    $raw = [string]$key.GetValue("Path", "", [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
  } finally {
    $key.Close()
  }
  if ([string]::IsNullOrWhiteSpace($raw)) { return "" }
  return [Environment]::ExpandEnvironmentVariables($raw)
}

function Merge-PathEntries([string[]]$Chunks) {
  $seen = New-Object "System.Collections.Generic.HashSet[string]" ([StringComparer]::OrdinalIgnoreCase)
  $out = New-Object System.Collections.Generic.List[string]
  foreach ($chunk in $Chunks) {
    if ([string]::IsNullOrWhiteSpace($chunk)) { continue }
    foreach ($part in ($chunk -split ";")) {
      $p = $part.Trim()
      if (-not $p) { continue }
      if ($seen.Add($p.TrimEnd("\"))) { [void]$out.Add($p) }
    }
  }
  return ($out -join ";")
}

# Registry PATH is the full list (including dub past Explorer's ~2047-character
# cliff). The process PATH is kept as well so CI tools such as setup-dlang's
# dub are not wiped when this script starts.
$env:PATH = Merge-PathEntries @(
  (Read-RegistryPath "Machine"),
  (Read-RegistryPath "User"),
  $env:PATH
)

$desktop = Split-Path -Parent $PSScriptRoot
$repo = Split-Path -Parent $desktop
$stage = Join-Path $desktop "src-tauri\engine"
New-Item -ItemType Directory -Force -Path $stage | Out-Null

$stamp = Join-Path $repo "scripts\stamp-version.ps1"
& $stamp -RepoRoot $repo
if (-not $?) { throw "scripts/stamp-version.ps1 failed" }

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
      $rel = $m.Groups[1].Value
      $abs = [IO.Path]::GetFullPath((Join-Path $repo $rel))
      if (-not (Test-Path $abs)) {
        $parentFallback = [IO.Path]::GetFullPath((Join-Path (Split-Path $repo -Parent) $rel))
        if (Test-Path $parentFallback) { $abs = $parentFallback }
      }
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
        $rel = $m.Groups[1].Value
        $abs = [IO.Path]::GetFullPath((Join-Path $repo $rel))
        if (-not (Test-Path $abs)) {
          $parentFallback = [IO.Path]::GetFullPath((Join-Path (Split-Path $repo -Parent) $rel))
          if (Test-Path $parentFallback) { $abs = $parentFallback }
        }
        '"path":"' + ($abs -replace '\\', '/') + '"'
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

function Resolve-OshShimStub {
  if ($env:OSH_SHIM_STUB -and (Test-Path $env:OSH_SHIM_STUB)) {
    return (Resolve-Path $env:OSH_SHIM_STUB).Path
  }
  $sibling = Join-Path (Split-Path $repo -Parent) "ibex-install-builder\osh-shim.exe"
  if (Test-Path $sibling) {
    return (Resolve-Path $sibling).Path
  }
  $ownerSibling = Join-Path (Split-Path (Split-Path $repo -Parent) -Parent) "ibex-install-builder\osh-shim.exe"
  if (Test-Path $ownerSibling) {
    return (Resolve-Path $ownerSibling).Path
  }
  throw "osh-shim.exe not found (FreeCLI SH-3 dispatcher). Set OSH_SHIM_STUB to the stub, or keep a checkout of dev-centr/ibex-install-builder next to rundock."
}
$oshShim = Resolve-OshShimStub
Copy-Item -Force $oshShim (Join-Path $stage "osh-shim.exe")
Write-Host "Staged osh-shim dispatcher: $(Join-Path $stage 'osh-shim.exe') (from $oshShim)"

Push-Location $desktop
try {
  & pnpm.cmd install
  if ($LASTEXITCODE -ne 0) { throw "pnpm install failed" }
  & cargo tauri build --bundles ($Bundles -join ",")
  if ($LASTEXITCODE -ne 0) { throw "cargo tauri build failed" }
} finally { Pop-Location }

Get-ChildItem (Join-Path $desktop "src-tauri\target\release\bundle") -Recurse -Include *.exe, *.msi |
  ForEach-Object { Write-Host "Built: $($_.FullName)" }
