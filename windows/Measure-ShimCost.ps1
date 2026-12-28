#!pwsh

<#
.SYNOPSIS
  Measure again the figures in the shim-cost note, changing nothing: how the
  mise shims divide among the farm's outcomes, how long one tool takes to start
  through its shim and through its farm entry, and what `mise activate` adds.

.DESCRIPTION
  Read-only. It never writes to the shims folder, the farm or the registry,
  and prints no path from the user profile, so its output can be pasted into a
  note as it is.

  Counts: the shims are divided as Sync-MiseBinFarm.ps1 would divide them,
  with the same functions (MiseBinFarm.ps1), the same exclusion names (read
  from the sync script's own source) and the same bin-path order. A farm
  that was last synced under an older rule differs from this division; the
  difference is what a new sync would change. `mise bin-paths` follows the
  mise configuration of the folder it runs in, so the versions a link would
  point at, and which tools mise resolves at all, can change with the folder.

  Timing: `<Tool> --version` is run Runs times through the shim and through
  the farm entry, after one run that is not counted, with its output
  discarded. The median, minimum and maximum are in milliseconds. `cmd /c
  exit` is timed the same way as the floor of starting one process. The
  figures belong to the machine they were taken on, and to what else it was
  doing: another job's load shows in the maximum first.

  Activation: `mise hook-env`, the process `mise activate` runs before every
  prompt, is timed the same way, and the PATH of a fresh pwsh is measured
  before and after one hook-env. The PATH it adds depends on the folder the
  script is run from and the tools mise has installed.

.PARAMETER Part
  Counts, Timing, Activation or All.

.PARAMETER Tool
  The tool timed for the shim against the farm. It must be in both.

.PARAMETER Runs
  How many counted runs each timing takes.
#>
param(
  [ValidateSet('Counts', 'Timing', 'Activation', 'All')][string]$Part = 'All',
  [string]$Tool = 'bat',
  [ValidateRange(3, 200)][int]$Runs = 15
)

. (Join-Path $PSScriptRoot 'MiseBinFarm.ps1')

function Get-ShimExclusion {
  <#
  .SYNOPSIS
    The names Sync-MiseBinFarm.ps1 keeps out of the farm, read from its source.

  .DESCRIPTION
    Parsed from the sync script's `$exclude` list rather than copied, so the
    two cannot drift apart. Throws when the list is not there: an empty
    exclusion would be reported as a count.
  #>
  param([Parameter(Mandatory)][string]$SyncScript)
  $ast = [System.Management.Automation.Language.Parser]::ParseFile($SyncScript, [ref]$null, [ref]$null)
  $assignment = $ast.FindAll({
      $args[0] -is [System.Management.Automation.Language.AssignmentStatementAst] -and
      $args[0].Left -is [System.Management.Automation.Language.VariableExpressionAst] -and
      $args[0].Left.VariablePath.UserPath -eq 'exclude'
    }, $true) | Select-Object -First 1
  if (-not $assignment) { throw "no `$exclude list found in $SyncScript" }
  $assignment.Right.FindAll({ $args[0] -is [System.Management.Automation.Language.StringConstantExpressionAst] }, $true) |
    ForEach-Object { $_.Value }
}

function Get-ShimClassification {
  <#
  .SYNOPSIS
    Where each shim .exe in ShimsDir ends up in the farm: Total, Count per
    reason and Items (Name, Reason).

  .DESCRIPTION
    Reasons: Link and Wrapper are farm entries. ExcludedByName matches an
    Exclude pattern. NoTarget is a shim no bin path resolves. DllBeside is an
    exe with a DLL in its folder, left on its shim. NothingRunnable is an
    extensionless script with no .cmd or .bat beside it. The counts add up to
    Total.
  #>
  param(
    [Parameter(Mandatory)][string]$ShimsDir,
    [Parameter(Mandatory)][string[]]$BinPath,
    [string[]]$Exclude = @()
  )
  $count = [ordered]@{ Link = 0; Wrapper = 0; ExcludedByName = 0; NoTarget = 0; DllBeside = 0; NothingRunnable = 0 }
  $items = foreach ($shim in Get-ChildItem -LiteralPath $ShimsDir -Filter '*.exe' -File) {
    $name = $shim.BaseName
    $reason = if ($Exclude | Where-Object { $name -like $_ }) {
      'ExcludedByName'
    } elseif (-not ($target = Find-FarmTarget -Name $name -BinPath $BinPath)) {
      'NoTarget'
    } elseif ($entry = Resolve-FarmEntry -Name $name -Target $target) {
      $entry.Kind
    } elseif ([IO.Path]::GetExtension($target) -eq '.exe') {
      'DllBeside'
    } else {
      'NothingRunnable'
    }
    $count[$reason]++
    [pscustomobject]@{ Name = $name; Reason = $reason }
  }
  [pscustomobject]@{ Total = @($items).Count; Count = $count; Items = @($items) }
}

function Get-LaunchSummary {
  <#
  .SYNOPSIS
    Median, Min, Max and Count of a list of durations in milliseconds.
  #>
  param([Parameter(Mandatory)][double[]]$Milliseconds)
  $sorted = @($Milliseconds | Sort-Object)
  $n = $sorted.Count
  $median = if ($n % 2) { $sorted[($n - 1) / 2] } else { ($sorted[$n / 2 - 1] + $sorted[$n / 2]) / 2 }
  [pscustomobject]@{ Median = $median; Min = $sorted[0]; Max = $sorted[-1]; Count = $n }
}

function Measure-Launch {
  <#
  .SYNOPSIS
    Run Command once uncounted and then Runs times, timing each, and return
    its Get-LaunchSummary.
  #>
  param(
    [Parameter(Mandatory)][scriptblock]$Command,
    [Parameter(Mandatory)][int]$Runs
  )
  & $Command | Out-Null
  $samples = foreach ($i in 1..$Runs) { (Measure-Command { & $Command | Out-Null }).TotalMilliseconds }
  Get-LaunchSummary $samples
}

function ConvertTo-MiseVersion {
  <#
  .SYNOPSIS
    The version in the first line `mise --version` prints, such as 2026.7.13.
  #>
  param([Parameter(Mandatory)][string]$Text)
  ($Text.Trim() -split '\s+')[0]
}

function Get-MeasurementContext {
  <#
  .SYNOPSIS
    The date, and the mise, pwsh and Windows build versions the figures belong to.
  #>
  [pscustomobject]@{
    Date         = Get-Date -Format 'yyyy-MM-dd'
    Mise         = ConvertTo-MiseVersion (@(& mise --version 2>$null)[0])
    Pwsh         = $PSVersionTable.PSVersion.ToString()
    WindowsBuild = [Environment]::OSVersion.Version.Build
  }
}

function Format-ShimCostReport {
  <#
  .SYNOPSIS
    The lines to paste into a note: context first, then whichever of the
    counts, timings and activation figures were measured.
  #>
  param(
    [Parameter(Mandatory)]$Context,
    $Classification,
    [System.Collections.IDictionary]$Timing,
    $Activation,
    [string]$Tool = 'bat'
  )
  "measured $($Context.Date) with mise $($Context.Mise), pwsh $($Context.Pwsh), Windows build $($Context.WindowsBuild)"
  if ($Classification) {
    "shim .exe files: $($Classification.Total)"
    foreach ($reason in $Classification.Count.GetEnumerator()) { '  {0,-16} {1}' -f $reason.Key, $reason.Value }
  }
  if ($Timing) {
    $runs = @($Timing.Values)[0].Count
    "$Tool --version, $runs runs each, output discarded, milliseconds"
    foreach ($row in $Timing.GetEnumerator()) {
      '  {0,-12} median {1,7:N1}   min {2,7:N1}   max {3,7:N1}' -f $row.Key, $row.Value.Median, $row.Value.Min, $row.Value.Max
    }
  }
  if ($Activation) {
    "mise hook-env, $($Activation.Timing.Count) runs each, output discarded, milliseconds"
    '  {0,-12} median {1,7:N1}   min {2,7:N1}   max {3,7:N1}' -f 'hook-env', $Activation.Timing.Median, $Activation.Timing.Min, $Activation.Timing.Max
    "PATH of a fresh pwsh: $($Activation.PathBefore) characters, $($Activation.PathAfter) after one hook-env"
  }
}

function Get-MiseBinPath {
  <#
  .SYNOPSIS
    `mise bin-paths` with ~/.cargo/bin last, the order the sync searches them in.
  #>
  $cargoBin = Join-Path ($env:CARGO_HOME ?? (Join-Path $HOME '.cargo')) 'bin'
  @(& mise bin-paths 2>$null | Sort-Object -Stable { $_ -eq $cargoBin })
}

if ($MyInvocation.InvocationName -eq '.') { return }

$ErrorActionPreference = 'Stop'
$shimsDir = Join-Path $env:LOCALAPPDATA 'mise\shims'
$farmDir = Join-Path $env:LOCALAPPDATA 'mise\bin'

$classification = $null
if ($Part -in 'Counts', 'All') {
  $classification = Get-ShimClassification -ShimsDir $shimsDir -BinPath (Get-MiseBinPath) `
    -Exclude (Get-ShimExclusion -SyncScript (Join-Path $PSScriptRoot 'Sync-MiseBinFarm.ps1'))
}

$timing = $null
if ($Part -in 'Timing', 'All') {
  $viaShim = Join-Path $shimsDir "$Tool.exe"
  $viaFarm = Join-Path $farmDir "$Tool.exe"
  foreach ($path in $viaShim, $viaFarm) {
    if (-not (Test-Path -LiteralPath $path)) { throw "$Tool is not in both the shims and the farm" }
  }
  $timing = [ordered]@{
    'cmd /c exit' = Measure-Launch -Command { & cmd /c exit } -Runs $Runs
    'shim'        = Measure-Launch -Command { & $viaShim --version } -Runs $Runs
    'farm link'   = Measure-Launch -Command { & $viaFarm --version } -Runs $Runs
  }
}

$activation = $null
if ($Part -in 'Activation', 'All') {
  $lengths = pwsh -NoProfile -Command '$before = $env:Path.Length; mise hook-env -s pwsh 2>$null | Out-String | Invoke-Expression; "$before $($env:Path.Length)"'
  $before, $after = ($lengths | Select-Object -Last 1) -split ' '
  $activation = [pscustomobject]@{
    Timing     = Measure-Launch -Command { & mise hook-env -s pwsh 2>$null } -Runs $Runs
    PathBefore = $before
    PathAfter  = $after
  }
}

Format-ShimCostReport -Context (Get-MeasurementContext) -Classification $classification -Timing $timing -Activation $activation -Tool $Tool
