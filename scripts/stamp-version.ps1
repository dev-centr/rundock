<#
.SYNOPSIS
  Copy the repo-root VERSION into the desktop package files that cannot read it themselves.

.DESCRIPTION
  The single source of truth is the root VERSION file (a dotted triple and a newline).
  This script writes that version into:
    - desktop/package.json (the Node package version)
    - desktop/src-tauri/Cargo.toml (the rundock-desktop package version)
    - desktop/src-tauri/Cargo.lock (only the rundock-desktop package entry)

  It does not touch desktop/src-tauri/tauri.conf.json. That file points at
  "../package.json", which Tauri reads for the app version.

  The D engine, CLI, and client library import VERSION at compile time, so they
  are not stamped.

  Compatible with Windows PowerShell 5.1 and PowerShell 7.
#>
[CmdletBinding()]
param(
  [string]$RepoRoot
)
$ErrorActionPreference = "Stop"

if (-not $RepoRoot) {
  $RepoRoot = Split-Path -Parent $PSScriptRoot
}
$RepoRoot = [IO.Path]::GetFullPath($RepoRoot)
$versionPath = Join-Path $RepoRoot "VERSION"
if (-not (Test-Path $versionPath)) {
  throw "VERSION file not found at $versionPath"
}

function Read-Utf8([string]$Path) {
  return [IO.File]::ReadAllText($Path)
}
function Write-Utf8Lf([string]$Path, [string]$Content) {
  $lf = $Content -replace "`r`n", "`n" -replace "`r", "`n"
  if ($lf.Length -eq 0 -or $lf[-1] -ne "`n") { $lf += "`n" }
  [IO.File]::WriteAllText($Path, $lf, [Text.UTF8Encoding]::new($false))
}

$ver = (Read-Utf8 $versionPath).Trim()
if ($ver -notmatch '^\d+\.\d+\.\d+$') {
  throw "VERSION must be a dotted triple such as 0.1.6 (got '$ver')"
}

$pkgPath = Join-Path $RepoRoot "desktop\package.json"
$pkg = Read-Utf8 $pkgPath
$pkg2 = [regex]::Replace($pkg, '(?m)^(\s*"version"\s*:\s*")\d+\.\d+\.\d+(")', ('${1}' + $ver + '${2}'), 1)
if ($pkg2 -eq $pkg -and $pkg -notmatch ('(?m)^\s*"version"\s*:\s*"' + [regex]::Escape($ver) + '"')) {
  throw "Could not find a top-level dotted version in desktop/package.json"
}
Write-Utf8Lf $pkgPath $pkg2

$tomlPath = Join-Path $RepoRoot "desktop\src-tauri\Cargo.toml"
$toml = Read-Utf8 $tomlPath
$toml2 = [regex]::Replace($toml, '(?m)^version\s*=\s*"[^"]+"', ('version = "' + $ver + '"'), 1)
if ($toml2 -eq $toml -and $toml -notmatch ('(?m)^version\s*=\s*"' + [regex]::Escape($ver) + '"')) {
  throw "Could not find the package version in desktop/src-tauri/Cargo.toml"
}
Write-Utf8Lf $tomlPath $toml2

$lockPath = Join-Path $RepoRoot "desktop\src-tauri\Cargo.lock"
$lock = Read-Utf8 $lockPath
$lock2 = [regex]::Replace(
  $lock,
  '(?m)(^name = "rundock-desktop"\r?\nversion = ")[^"]+(")',
  ('${1}' + $ver + '${2}'),
  1
)
if ($lock2 -eq $lock -and $lock -notmatch ('(?m)^name = "rundock-desktop"\r?\nversion = "' + [regex]::Escape($ver) + '"')) {
  throw "Could not find the rundock-desktop package entry in desktop/src-tauri/Cargo.lock"
}
Write-Utf8Lf $lockPath $lock2

Write-Host "Stamped desktop package files to $ver (from VERSION)"
