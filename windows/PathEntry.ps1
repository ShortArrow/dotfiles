#!pwsh

<#
.SYNOPSIS
  Two spellings of one PATH entry, so the registry's PATH and the declared
  file compare equal when they mean the same directory.
#>

function Get-EnvMap {
  # Sort by value length so the longest match is picked first when normalizing.
  Get-ChildItem Env: |
    Where-Object { $_.Value } |
    Sort-Object { $_.Value.Length } -Descending
}

function Normalize-ToResolve {
  param([string]$Path)
  if ([string]::IsNullOrWhiteSpace($Path)) { return $null }
  $Expanded = [Environment]::ExpandEnvironmentVariables($Path.Trim())
  $Resolved = Resolve-Path -LiteralPath $Expanded -ErrorAction SilentlyContinue
  $Candidate = if ($Resolved) { $Resolved.ProviderPath } else { $Expanded }
  return $Candidate.TrimEnd('\', '/').ToLowerInvariant()
}

function Normalize-ToEnvPlaceholder {
  param(
    [string]$Path,
    [System.Collections.IEnumerable]$EnvMap
  )
  if ([string]::IsNullOrWhiteSpace($Path)) { return $null }
  $Expanded = [Environment]::ExpandEnvironmentVariables($Path.Trim())
  foreach ($Item in $EnvMap) {
    $Value = $Item.Value
    if (-not $Value) { continue }
    if ($Expanded.StartsWith($Value, [System.StringComparison]::OrdinalIgnoreCase)) {
      $Suffix = $Expanded.Substring($Value.Length).TrimStart('\', '/')
      $Prefix = "%$($Item.Name)%"
      $Candidate = if ($Suffix) { "$Prefix\$Suffix" } else { $Prefix }
      return $Candidate.TrimEnd('\', '/').ToLowerInvariant()
    }
  }
  return $Expanded.TrimEnd('\', '/').ToLowerInvariant()
}
