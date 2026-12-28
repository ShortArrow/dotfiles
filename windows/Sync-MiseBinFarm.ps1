#!pwsh

<#
.SYNOPSIS
  Rebuild %LocalAppData%\mise\bin — symlinks to the real executables of
  mise-managed tools.

.DESCRIPTION
  A mise shim launches mise, which resolves the tool and launches it: three
  processes for one command. Under a managed AV that taxes every process
  creation ~150 ms, a 15 ms tool costs 170 ms through its shim — and the
  extra console middleman can also swallow pager exits, leaving bat unable
  to return to the prompt.

  A symlink launches the real executable directly. One process, 15 ms, and
  one 44-character PATH entry instead of twenty install directories, which
  is what keeps cmd.exe's 8191-character expansion under budget where
  `mise activate` would not.

  The cost is freshness: an upgrade moves the versioned install directory
  and strands the link. Run this after `mise install`/`mise up`; the doctor
  reports stranded links.

  A tool whose entry point is a batch file — an npm package's .cmd,
  gradle's .bat — gets a one-line .cmd wrapper instead of a link (see
  MiseBinFarm.ps1): through its shim mise would run it under a PATH holding
  every install directory, past what cmd.exe accepts.

  Interpreters that locate their standard library relative to the exe are
  excluded — through a symlink they would look in the farm and find
  nothing. An exe with a DLL beside it — every JDK tool, openocd — is left
  on its shim for the same reason (see MiseBinFarm.ps1). The rust family is
  excluded because ~/.cargo/bin is already on
  the persistent PATH.

  ~/.cargo/bin, which mise lists as rust's bin path, is searched last: a
  `cargo install` left there would otherwise shadow the mise-managed tool
  of the same name, while a tool only cargo installed is still linked.

  The bin paths come from the global mise configuration, so the result is
  the same from any folder: a project that pins another version of a tool
  does not move that tool's link.

  Before it changes anything the farm's files are copied to a sibling
  folder, <farm>.bak-<time>, and the newest three copies are kept. -Restore
  puts the newest copy back (-From names another one, which has to be one
  of this farm's copies and hold files); the farm as it was is copied aside
  first, so a restore can be undone too. A copy is made under another name
  and renamed when complete, so one that failed midway is never restored.

  The sync stops, leaving the farm as it is, when mise fails, lists no bin
  path or a folder that does not exist, when the plan would remove every
  file of the farm, or when it would prune more than half of them (a partial
  answer from mise looks like that; -AllowLargePrune confirms the plan).
  -WhatIf writes nothing, and a parameter name that does not exist is an
  error instead of a sync that runs.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
  [string]$Farm = (Join-Path $env:LOCALAPPDATA 'mise\bin'),
  [switch]$Restore,
  [string]$From,
  [switch]$AllowLargePrune
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/MiseBinFarm.ps1"

$exclude = @('python*', 'pip*', 'cargo*', 'rustc*', 'rustup', 'rust-*', 'rustfmt', 'clippy*', 'rls', 'rustdoc')

if ($From -and -not $Restore)
{
  throw '-From names the backup to restore, so it needs -Restore'
}

if ($Restore)
{
  if ($PSCmdlet.ShouldProcess($Farm, 'copy the farm aside, then restore it from a backup'))
  {
    $result = Restore-FarmBackup -Farm $Farm -Backup $From
    Write-Host "farm: restored from $($result.Restored)"
    if ($result.PreviousKept) { Write-Host "farm: the farm before the restore is kept in $($result.PreviousKept)" }
  }
  return
}

$cargoBin = Join-Path ($env:CARGO_HOME ?? (Join-Path $HOME '.cargo')) 'bin'
$binPaths = @(Get-GlobalBinPath | Sort-Object -Stable { $_ -eq $cargoBin })

$shims = Join-Path $env:LOCALAPPDATA 'mise\shims'
if (-not (Test-Path -LiteralPath $shims))
{
  throw "mise shims directory not found: $shims"
}

$wanted = Get-FarmWanted -ShimsDir $shims -BinPath $binPaths -Exclude $exclude
$changes = Get-FarmChanges -Farm $Farm -Wanted $wanted
Assert-FarmPlan -Farm $Farm -Changes $changes -AllowLargePrune:$AllowLargePrune
$result = [pscustomobject]@{ Created = 0; Updated = 0; Pruned = 0 }
if ($changes.Any -and $PSCmdlet.ShouldProcess($Farm, ("copy the farm aside, then create {0}, update {1} and prune {2} files" -f @($changes.Create).Count, @($changes.Update).Count, @($changes.Prune).Count)))
{
  $backup = Backup-Farm -Farm $Farm
  if ($backup) { Write-Host "farm: the entries before this sync are copied to $backup (sync with -Restore to put them back)" }
  $result = Invoke-FarmChanges -Farm $Farm -Changes $changes
}

Write-Host ("farm: {0} entries ({1} created, {2} updated, {3} pruned)" -f $wanted.Count, $result.Created, $result.Updated, $result.Pruned)
