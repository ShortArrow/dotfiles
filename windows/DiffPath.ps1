#!pwsh
param(
  [ValidateSet("User", "Machine")]
  [string]$Target = "User",

  [ValidateSet("env", "resolve")]
  [string]$Mode = "env"
)

. "$PSScriptRoot/PathEntry.ps1"

[bool]$IsUser = $Target -eq "User"
[string]$Source = $IsUser ? "$PSScriptRoot/PATH.txt" : "$PSScriptRoot/SYSTEM_PATH.txt"
[string]$UserPath = "HKCU:\Environment"
[string]$SystemPath = "HKLM:\System\CurrentControlSet\Control\Session Manager\Environment"
[string]$PathRegistryLocation = $IsUser ? $UserPath : $SystemPath

$DesiredRaw = Get-Content -Path $Source
$CurrentPathEntry = Get-ItemProperty -Path $PathRegistryLocation -Name Path
$CurrentRaw = $CurrentPathEntry.Path -split ";"

$EnvMap = Get-EnvMap

if ($Mode -eq "resolve") {
  $Desired = $DesiredRaw | ForEach-Object { Normalize-ToResolve $_ } | Where-Object { $_ }
  $Current = $CurrentRaw | ForEach-Object { Normalize-ToResolve $_ } | Where-Object { $_ }
} else {
  $Desired = $DesiredRaw | ForEach-Object { Normalize-ToEnvPlaceholder $_ $EnvMap } | Where-Object { $_ }
  $Current = $CurrentRaw | ForEach-Object { Normalize-ToEnvPlaceholder $_ $EnvMap } | Where-Object { $_ }
}

$Missing = $Desired | Where-Object { $_ -notin $Current }
$Extra = $Current | Where-Object { $_ -notin $Desired }

Write-Host -ForegroundColor Yellow "Target: $Target  (reference: $Source)"
Write-Host -ForegroundColor Yellow "Mode: $Mode"
Write-Host -ForegroundColor Yellow "Desired entries: $($Desired.Count); Current entries: $($Current.Count)"

if ($Missing.Count -eq 0 -and $Extra.Count -eq 0) {
  Write-Host -ForegroundColor Green "$Target PATH matches $(Split-Path -Leaf $Source) under '$Mode' normalization."
  exit 0
}

if ($Missing.Count -gt 0) {
  Write-Host -ForegroundColor Red "Missing (present in $(Split-Path -Leaf $Source), absent in current $Target PATH):"
  $Missing | ForEach-Object { Write-Host "  $_" }
}

if ($Extra.Count -gt 0) {
  Write-Host -ForegroundColor Cyan "Extra (present in current $Target PATH, absent in $(Split-Path -Leaf $Source)):"
  $Extra | ForEach-Object { Write-Host "  $_" }
}
