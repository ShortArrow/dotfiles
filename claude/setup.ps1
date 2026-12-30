#!pwsh
. "$PSScriptRoot/../lib/_lib.ps1"
. "$PSScriptRoot/../lib/Merge-JsonSettings.ps1"

Set-DotfileLinks -ToolName 'claude'

# Helpful nudge: Teams notifier needs $USERPROFILE/.claude/.env
$envPath = Join-Path $env:USERPROFILE '.claude/.env'
if (-not (Test-Path -LiteralPath $envPath)) {
  Write-DotfileWarn ".env not found at $envPath"
  Write-DotfileWarn "  copy from $PSScriptRoot/env.sample and set TEAMS_WEBHOOK_URL"
}

# settings.json stays machine-local because it carries this machine's
# permission rules, so the shared keys are merged in rather than linked.
# A shared allowlist would hand every machine the rules of whichever machine
# wrote it last, so `permissions` never travels. `autoMode` stays too: its
# environment names the repositories and organisations this machine works on.
# A hook that someone added to settings.json (another tool, or by hand) stays: the
# record next to it holds the hooks of the previous apply, so a hook the sample has
# since retired goes and one the sample never carried stays.
Update-JsonSettingsFile `
  -SettingsPath (Join-Path $env:USERPROFILE '.claude/settings.json') `
  -SamplePath (Join-Path $PSScriptRoot 'settings.sample.json') `
  -ProtectedKeys @('permissions', 'autoMode') `
  -HooksRecordPath (Join-Path $env:USERPROFILE '.claude/settings.hooks.applied.json') `
  -LegacyHooksPath (Join-Path $PSScriptRoot 'settings.hooks.legacy.json') | Out-Null
