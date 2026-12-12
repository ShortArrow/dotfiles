#!pwsh

# Supply-chain guards on the tool installers.
#
# mise installs npm packages through aube, which refuses anything under a
# thousand weekly downloads, and holds back releases younger than
# minimum_release_age. Both guards are global: weakening one to admit a single
# package removes it for every package declared now and later, and does so
# silently — the guard is not overridden, it stops being consulted.
#
# The second check asks what an npm package actually asserts. A matching
# version number proves nothing, and a maintainer handle resembling a GitHub
# account is circumstantial. A SLSA provenance attestation is neither: it binds
# the published tarball to the repository and CI job that produced it. Packages
# without one are not thereby malicious — most are simply published by hand —
# but they cannot be verified, so adding one is a decision rather than a check.

. "$PSScriptRoot/SupplyChainGuard.ps1"

$miseConfig = Join-Path $env:USERPROFILE '.config/mise/config.toml'

Write-Host ""
Write-Host "Checking supply-chain guards..." -ForegroundColor Cyan

function Show-SupplyChainResult([bool]$IsOK, [string]$Message)
{
  Write-Host "- [" -NoNewline
  Write-Host $($IsOK ? "OK" : "NG") -ForegroundColor $($IsOK ? "Green" : "Red") -NoNewline
  Write-Host "]: $Message"
}

if (-not (Test-Path -LiteralPath $miseConfig))
{
  Show-SupplyChainResult $false "mise config not found at $miseConfig"
  return
}

$configText = Get-Content -LiteralPath $miseConfig -Raw

$found = @(Find-WeakenedGuard -ConfigText $configText)
if ($found.Count -eq 0)
{
  Show-SupplyChainResult $true "no guard is disabled in mise config"
} else
{
  Show-SupplyChainResult $false "$($found.Count) guard(s) disabled"
  $found | ForEach-Object { Write-Host "    $_" -ForegroundColor Yellow }
}

# Provenance of the declared npm tools.
$npmTools = @(Get-DeclaredNpmTool -ConfigText $configText)

if ($npmTools.Count -eq 0)
{
  return
}

$unattested = @()
foreach ($tool in $npmTools)
{
  try
  {
    $meta = Invoke-RestMethod "https://registry.npmjs.org/$tool" -TimeoutSec 15 -ErrorAction Stop
    $latest = $meta.'dist-tags'.latest
    if (-not $meta.versions.$latest.dist.attestations)
    {
      $unattested += $tool
    }
  } catch
  {
    $unattested += "$tool (registry lookup failed)"
  }
}

# Reported rather than failed. Publishing without an attestation is ordinary,
# not suspicious — it only means provenance cannot be checked mechanically, so
# adding such a package is a judgement someone has to make and own.
$attested = $npmTools.Count - $unattested.Count
Write-Host "- [" -NoNewline
Write-Host "i" -ForegroundColor Cyan -NoNewline
Write-Host "]: " -NoNewline
Write-Host "$attested of $($npmTools.Count) npm tool(s) publish a provenance attestation" -ForegroundColor DarkGray
$unattested | ForEach-Object { Write-Host "    unverifiable: $_" -ForegroundColor DarkGray }
