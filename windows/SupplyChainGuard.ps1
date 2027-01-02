#!pwsh

<#
.SYNOPSIS
  What a mise config says about the installers' supply-chain guards.
#>

function Find-WeakenedGuard {
  <# .SYNOPSIS One sentence for each guard the config text disables; nothing when none is. #>
  param([Parameter(Mandatory)][AllowEmptyString()][string]$ConfigText)
  $weakeners = @(
    @{ Pattern = 'npm\.package_manager\s*=\s*"npm"'; Says = 'npm.package_manager = "npm" bypasses aube''s download-count guard for every npm tool' },
    @{ Pattern = 'lowDownloadThreshold\s*=\s*0';     Says = 'lowDownloadThreshold = 0 disables the download-count guard' },
    @{ Pattern = 'minimum_release_age\s*=\s*"?0';    Says = 'minimum_release_age = 0 installs releases the moment they are published' }
  )
  $weakeners | Where-Object { $ConfigText -match $_.Pattern } | ForEach-Object { $_.Says }
}

function Get-DeclaredNpmTool {
  <# .SYNOPSIS The package names of the "npm:<name>" tools the config text declares. #>
  param([Parameter(Mandatory)][AllowEmptyString()][string]$ConfigText)
  [regex]::Matches($ConfigText, '(?m)^\s*"npm:([^"]+)"\s*=') | ForEach-Object { $_.Groups[1].Value }
}
