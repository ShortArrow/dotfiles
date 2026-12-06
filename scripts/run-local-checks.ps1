#!pwsh
<#
.SYNOPSIS
Run the repository's tests and the site build locally, without starving the
machine.

.DESCRIPTION
Runs every tracked *.test.sh, *.test.py and *.Tests.ps1, and, where the
repository has them, the content-parity check and a production Hugo build.
Each check writes <Out>/<name>.log, and <Out>/summary.txt lists one exit code
per check. The script exits 1 when any check failed.

The checks run in a child process, so the shell that called this script keeps
its priority and its location whatever happens. The child yields to whoever
else works on the machine as two environment variables say, set once per
machine: HEAVY_JOB_PRIORITY, the priority a heavy job runs at, and
HEAVY_JOB_CPUS, the cores it may use. They are the variables the heavy-jobs
skill in github.com/ShortArrow/skills reads.

  Windows        HEAVY_JOB_PRIORITY  Idle or BelowNormal; Idle when unset
                 HEAVY_JOB_CPUS      a hexadecimal affinity mask, e.g. FF00,
                                     naming only cores the machine has;
                                     every core when unset
  Linux          HEAVY_JOB_PRIORITY  a nice value, 10 to 19; 19 when unset
                 HEAVY_JOB_CPUS      a CPU list for taskset -c, e.g. 8-15;
                                     every core when unset
  macOS          HEAVY_JOB_PRIORITY  as on Linux
                 HEAVY_JOB_CPUS      not supported; ignored

A value outside these stops the script, naming the variable, before anything
runs. On Linux the CPU list is checked for its form only; whether it names
CPUs the machine has is left to taskset. Every process a check starts
inherits the priority and the cores.

The Neovim probes under nvim/tests are not run: they need the plugins
installed into the configuration under test, which nvim-tests.yml does in CI.
Nothing here opens a window.

.PARAMETER Out
The folder for the logs and the built site. Defaults to
$env:TEMP/dotfiles-checks.

.PARAMETER Repo
The repository to check. Defaults to the one this script is in.

.PARAMETER Parallel
How many checks run at once. Defaults to 2.

.PARAMETER Worker
Internal: marks the child process that runs the checks.
#>
param(
  [string]$Out = (Join-Path ([IO.Path]::GetTempPath()) 'dotfiles-checks'),
  [string]$Repo = (Split-Path -Parent $PSScriptRoot),
  [ValidateRange(1, 64)][int]$Parallel = 2,
  [switch]$Worker
)
$ErrorActionPreference = 'Stop'

function Get-SystemAffinityMask {
  <#
  .SYNOPSIS
  The affinity mask of every core Windows lets a process of this processor
  group use, whatever affinity this process itself was started with.
  #>
  Add-Type -Namespace RunLocalChecks -Name Native -MemberDefinition @'
[DllImport("kernel32.dll", SetLastError = true)]
public static extern bool GetProcessAffinityMask(IntPtr process, out UIntPtr processMask, out UIntPtr systemMask);
'@
  $processMask = [UIntPtr]::Zero
  $systemMask = [UIntPtr]::Zero
  if (-not [RunLocalChecks.Native]::GetProcessAffinityMask((Get-Process -Id $PID).Handle, [ref]$processMask, [ref]$systemMask)) {
    throw "GetProcessAffinityMask failed with error $([Runtime.InteropServices.Marshal]::GetLastWin32Error())"
  }
  $systemMask.ToUInt64()
}

function Get-HeavyJobSetting {
  <#
  .SYNOPSIS
  Read HEAVY_JOB_PRIORITY and HEAVY_JOB_CPUS for a platform, this one unless
  -Platform names another, defaults applied; throws naming the variable when
  a value is not one it takes.
  #>
  param(
    [ValidateSet('Windows', 'Linux', 'MacOS')]
    [string]$Platform = $(if ($IsWindows) { 'Windows' } elseif ($IsMacOS) { 'MacOS' } else { 'Linux' })
  )
  $priority = $env:HEAVY_JOB_PRIORITY
  $cpus = $env:HEAVY_JOB_CPUS
  if ($Platform -eq 'Windows') {
    if (-not $priority) { $priority = 'Idle' }
    if ($priority -notin 'Idle', 'BelowNormal') {
      throw "HEAVY_JOB_PRIORITY is '$priority'; on Windows it takes Idle or BelowNormal"
    }
    $mask = $null
    if ($cpus) {
      if ($cpus -notmatch '^(0x)?[0-9A-Fa-f]{1,16}\z' -or [Convert]::ToUInt64(($cpus -replace '^0x'), 16) -eq 0) {
        throw "HEAVY_JOB_CPUS is '$cpus'; on Windows it takes a non-zero hexadecimal affinity mask such as FF00"
      }
      $value = [Convert]::ToUInt64(($cpus -replace '^0x'), 16)
      $system = Get-SystemAffinityMask
      if (($value -band $system) -ne $value) {
        throw ("HEAVY_JOB_CPUS is '$cpus'; it names a core this machine does not have, whose cores are mask {0:X}" -f $system)
      }
      $mask = [BitConverter]::ToInt64([BitConverter]::GetBytes($value), 0)
    }
    return [pscustomobject]@{ Priority = $priority; Cpus = $mask }
  }
  if (-not $priority) { $priority = '19' }
  if ($priority -notmatch '^\d+\z' -or [int]$priority -lt 10 -or [int]$priority -gt 19) {
    throw "HEAVY_JOB_PRIORITY is '$priority'; on Linux and macOS it takes a nice value from 10 to 19"
  }
  if ($Platform -eq 'MacOS') { $cpus = $null }
  if ($cpus -and $cpus -notmatch '^\d+(-\d+)?(,\d+(-\d+)?)*\z') {
    throw "HEAVY_JOB_CPUS is '$cpus'; on Linux it takes a CPU list for taskset -c such as 8-15"
  }
  [pscustomobject]@{ Priority = [int]$priority; Cpus = $cpus }
}

# Dot-sourced, as the tests do, the script stops here with its functions defined.
if ($MyInvocation.InvocationName -eq '.') { return }

$setting = Get-HeavyJobSetting
$Repo = (Resolve-Path -LiteralPath $Repo).Path
$pwshPath = (Get-Process -Id $PID).Path

if (-not $Worker) {
  # The caller's shell is not lowered and does not move; the checks run in a
  # child whose exit code becomes this script's.
  $childArgs = @('-NoProfile', '-File', $PSCommandPath, '-Worker', '-Out', $Out, '-Repo', $Repo, '-Parallel', $Parallel)
  if ($IsWindows) {
    & $pwshPath @childArgs
  } else {
    $prefix = @('-n', $setting.Priority)
    if ($setting.Cpus) { $prefix += @('taskset', '-c', $setting.Cpus) }
    & nice @prefix $pwshPath @childArgs
  }
  exit $LASTEXITCODE
}

# The worker: on Windows it lowers itself before it starts anything, and
# Idle, BelowNormal and the affinity mask pass to every child it starts.
if ($IsWindows) {
  $self = Get-Process -Id $PID
  $self.PriorityClass = $setting.Priority
  if ($setting.Cpus) { $self.ProcessorAffinity = [IntPtr]$setting.Cpus }
}

New-Item -ItemType Directory -Force -Path $Out | Out-Null
Set-Location -LiteralPath $Repo

$bash = (Get-Command bash -ErrorAction Stop).Source
# On Windows, python3 on PATH may be the Store's app-execution alias, which
# exits 9009 instead of running anything; take the first one that runs.
$python = Get-Command python3, python -All -ErrorAction SilentlyContinue |
  Where-Object { & $_.Source -c 'import sys' 2>$null; $LASTEXITCODE -eq 0 } |
  Select-Object -First 1 -ExpandProperty Source
if (-not $python) { throw 'a working python3 or python is needed for the *.test.py checks and none on PATH runs' }

$hasSite = Test-Path -LiteralPath (Join-Path $Repo 'config/_default')
$hasParity = Test-Path -LiteralPath (Join-Path $Repo 'scripts/check-content-parity.sh')
if ($hasSite -and -not (Get-Command hugo -ErrorAction SilentlyContinue)) {
  throw 'hugo is needed for the site build; mise.toml pins the version'
}

$checks = @(
  foreach ($f in (git ls-files '*.test.sh')) { [pscustomobject]@{ Name = $f; Kind = 'sh'; Path = $f } }
  foreach ($f in (git ls-files '*.test.py')) { [pscustomobject]@{ Name = $f; Kind = 'py'; Path = $f } }
  foreach ($f in (git ls-files '*.Tests.ps1')) { [pscustomobject]@{ Name = $f; Kind = 'pester'; Path = $f } }
  if ($hasParity) { [pscustomobject]@{ Name = 'content-parity'; Kind = 'sh'; Path = 'scripts/check-content-parity.sh' } }
  if ($hasSite) { [pscustomobject]@{ Name = 'hugo-build'; Kind = 'hugo'; Path = '' } }
)

$results = $checks | ForEach-Object -ThrottleLimit $Parallel -Parallel {
  $c = $_
  Set-Location -LiteralPath $using:Repo
  $log = Join-Path $using:Out (($c.Name -replace '[\\/:]', '_') + '.log')
  switch ($c.Kind) {
    'sh' { & $using:bash $c.Path *> $log }
    'py' { & $using:python -I $c.Path *> $log }
    'pester' {
      $cmd = "`$c = New-PesterConfiguration; `$c.Run.Path = '$($c.Path)'; `$c.Run.Exit = `$true; `$c.Output.Verbosity = 'Detailed'; Invoke-Pester -Configuration `$c"
      & $using:pwshPath -NoProfile -Command $cmd *> $log
    }
    'hugo' {
      $env:HUGO_ENVIRONMENT = 'production'
      hugo --minify --printPathWarnings --destination (Join-Path $using:Out 'public') *> $log
    }
  }
  [pscustomobject]@{ Name = $c.Name; Exit = $LASTEXITCODE }
}

$summary = Join-Path $Out 'summary.txt'
$results | Sort-Object Name | ForEach-Object { '{0,4}  {1}' -f $_.Exit, $_.Name } | Set-Content -LiteralPath $summary
$failed = @($results | Where-Object Exit -ne 0)
Write-Host "$($results.Count) checks, $($failed.Count) failed; priority $($setting.Priority), cores $(if ($setting.Cpus) { $env:HEAVY_JOB_CPUS } else { 'all' }); logs in $Out"
exit ([int]($failed.Count -gt 0))
