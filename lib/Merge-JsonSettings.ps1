#!pwsh

<#
.SYNOPSIS
Overlay a repository's sample JSON onto a machine's settings file.

.DESCRIPTION
For applications whose settings file mixes what this repository shares with
what one machine accumulates on its own — Claude Code's permission entries,
Windows Terminal's generated profiles — the file is not a symlink. Only the
keys the sample declares travel, and they travel by being merged in rather
than by replacing the file.

A key the sample declares wins — that is what makes the sample the source of
truth. A key it says nothing about is left alone. A protected key is refused
even when the sample carries one, for a key whose shared value would hand
every machine the state of whichever machine wrote it last.

The merge reaches one level below the top. Where both sides hold an object
under a key, each child key the sample declares replaces its counterpart and
the rest are kept, so a sample can own `profiles.defaults` without touching
`profiles.list`. Below that, values replace wholesale rather than merging element by element, except that hooks are merged by entry when `-AppliedHooks` is given.
#>

Set-StrictMode -Version Latest

function ConvertTo-HashtableDeep
{
  param([Parameter(Mandatory)][AllowNull()]$InputObject)

  if ($null -eq $InputObject) { return $null }

  if ($InputObject -is [System.Collections.IDictionary])
  {
    $copy = @{}
    foreach ($key in $InputObject.Keys)
    {
      $copy[$key] = ConvertTo-HashtableDeep -InputObject $InputObject[$key]
    }
    return $copy
  }

  if ($InputObject -is [System.Management.Automation.PSCustomObject])
  {
    $copy = @{}
    foreach ($prop in $InputObject.PSObject.Properties)
    {
      $copy[$prop.Name] = ConvertTo-HashtableDeep -InputObject $prop.Value
    }
    return $copy
  }

  if ($InputObject -is [string]) { return $InputObject }

  if ($InputObject -is [System.Collections.IEnumerable])
  {
    # `return @(...)` would unwrap a one-element array back into its element,
    # turning a single-entry hooks list into the hook itself. Build the array
    # and hand it back through the pipeline-free comma operator instead.
    $items = [System.Collections.ArrayList]::new()
    foreach ($item in $InputObject)
    {
      [void]$items.Add((ConvertTo-HashtableDeep -InputObject $item))
    }
    return ,$items.ToArray()
  }

  return $InputObject
}

function ConvertTo-CanonicalJson
{
  <#
  .SYNOPSIS
  Render settings as JSON with object keys sorted, so two structurally equal
  settings compare equal as text.

  .DESCRIPTION
  Hashtables hand their keys back in whatever order the runtime chose, so a
  merge that changed nothing still serialises differently from the file it
  came from. Sorting the keys makes "did this apply change anything?" a string
  comparison. Array order is preserved — a hooks list is a sequence, and
  reordering it changes which hook runs first.
  #>
  param([Parameter(Mandatory)][AllowNull()]$InputObject)

  $canonical = ConvertTo-SortedKeys -InputObject (ConvertTo-HashtableDeep -InputObject $InputObject)
  return ($canonical | ConvertTo-Json -Depth 20 -Compress)
}

function ConvertTo-SortedKeys
{
  param([Parameter(Mandatory)][AllowNull()]$InputObject)

  if ($InputObject -is [System.Collections.IDictionary])
  {
    $sorted = [ordered]@{}
    foreach ($key in ($InputObject.Keys | Sort-Object))
    {
      $sorted[$key] = ConvertTo-SortedKeys -InputObject $InputObject[$key]
    }
    return $sorted
  }

  if (($InputObject -isnot [string]) -and ($InputObject -is [System.Collections.IEnumerable]))
  {
    $items = [System.Collections.ArrayList]::new()
    foreach ($item in $InputObject)
    {
      [void]$items.Add((ConvertTo-SortedKeys -InputObject $item))
    }
    return ,$items.ToArray()
  }

  return $InputObject
}

function Get-HookEntryKey
{
  <#
  .SYNOPSIS
  The identity of one hook inside its group: the group's fields other than
  `hooks` (the matcher) and the hook's command.

  .DESCRIPTION
  A hook with no command string is identified by its whole content.
  #>
  param(
    [Parameter(Mandatory)][System.Collections.IDictionary]$Group,
    [Parameter(Mandatory)][System.Collections.IDictionary]$Hook
  )

  $fields = @{}
  foreach ($name in $Group.Keys) { if ($name -ne 'hooks') { $fields[$name] = $Group[$name] } }
  $command = if ($Hook.Contains('command') -and $Hook['command'] -is [string]) {
    $Hook['command']
  } else {
    ConvertTo-CanonicalJson -InputObject $Hook
  }
  return "$(ConvertTo-CanonicalJson -InputObject $fields)`n$command"
}

function Get-HookEntryKeys
{
  param([AllowNull()]$Groups)

  $keys = [System.Collections.Generic.HashSet[string]]::new()
  foreach ($group in @($Groups))
  {
    if ($group -isnot [System.Collections.IDictionary] -or -not $group.Contains('hooks')) { continue }
    foreach ($hook in @($group['hooks']))
    {
      if ($hook -is [System.Collections.IDictionary]) { [void]$keys.Add((Get-HookEntryKey -Group $group -Hook $hook)) }
    }
  }
  return , $keys  # a comma keeps the set from being unrolled into its strings
}

function Merge-HookEntries
{
  <#
  .SYNOPSIS
  The sample's hooks, plus the hooks that someone else added to the settings.

  .DESCRIPTION
  A hook is identified by its event, its group's matcher and its command. A
  hook the sample carries takes the sample's form and place. A hook the
  sample does not carry stays unless the previous apply wrote it (it is in
  Applied): the sample has retired it since. A hook that stays joins the
  sample's group of the same matcher, after the sample's own hooks, or keeps a
  group of its own after the sample's groups. A command whose path changed is
  a retired hook and a new one, so the old path goes and the new one comes.
  #>
  param(
    [Parameter(Mandatory)][AllowNull()]$Current,
    [Parameter(Mandatory)]$Sample,
    [Parameter(Mandatory)][AllowNull()]$Applied
  )

  $result = ConvertTo-HashtableDeep -InputObject $Sample
  $currentHooks = ConvertTo-HashtableDeep -InputObject $Current
  $appliedHooks = ConvertTo-HashtableDeep -InputObject $Applied
  if ($null -eq $currentHooks) { $currentHooks = @{} }
  if ($null -eq $appliedHooks) { $appliedHooks = @{} }

  foreach ($event in $currentHooks.Keys)
  {
    $known = Get-HookEntryKeys -Groups $(if ($result.Contains($event)) { $result[$event] } else { @() })
    $known.UnionWith((Get-HookEntryKeys -Groups $(if ($appliedHooks.Contains($event)) { $appliedHooks[$event] } else { @() })))

    $groups = [System.Collections.ArrayList]::new()
    if ($result.Contains($event)) { foreach ($group in @($result[$event])) { [void]$groups.Add($group) } }

    foreach ($group in @($currentHooks[$event]))
    {
      if ($group -isnot [System.Collections.IDictionary] -or -not $group.Contains('hooks')) { continue }
      $kept = @(foreach ($hook in @($group['hooks']))
      {
        if (($hook -is [System.Collections.IDictionary]) -and -not $known.Contains((Get-HookEntryKey -Group $group -Hook $hook))) { $hook }
      })
      if ($kept.Count -eq 0) { continue }

      $fieldsOf = { param($g) $f = @{}; foreach ($n in $g.Keys) { if ($n -ne 'hooks') { $f[$n] = $g[$n] } }; ConvertTo-CanonicalJson -InputObject $f }
      $wanted = & $fieldsOf $group
      $target = $groups | Where-Object { (& $fieldsOf $_) -ceq $wanted } | Select-Object -First 1  # a matcher is case-sensitive
      if ($null -eq $target)
      {
        $own = @{}
        foreach ($n in $group.Keys) { if ($n -ne 'hooks') { $own[$n] = $group[$n] } }
        $own['hooks'] = $kept
        [void]$groups.Add($own)
      }
      else
      {
        $present = @()
        if ($target.Contains('hooks') -and $null -ne $target['hooks']) { $present = @($target['hooks']) }
        $target['hooks'] = @($present + $kept)
      }
    }

    if ($groups.Count -gt 0) { $result[$event] = $groups.ToArray() }
  }
  return $result
}

function Merge-JsonSettings
{
  param(
    [Parameter(Mandatory)][AllowNull()]$Current,
    [Parameter(Mandatory)][AllowNull()]$Sample,
    [string[]]$ProtectedKeys = @(),
    # The sample's `hooks` as the previous apply wrote them. Given (even empty), hooks that are not
    # the sample's stay; left out, the sample's hooks replace the live ones whole.
    [AllowNull()]$AppliedHooks
  )

  $merged = ConvertTo-HashtableDeep -InputObject $Current
  if ($null -eq $merged) { $merged = @{} }

  $incoming = ConvertTo-HashtableDeep -InputObject $Sample
  if ($null -eq $incoming) { return $merged }

  foreach ($key in $incoming.Keys)
  {
    if ($ProtectedKeys -contains $key) { continue }

    $value = $incoming[$key]
    $existing = if ($merged.ContainsKey($key)) { $merged[$key] } else { $null }

    if (($key -eq 'hooks') -and $PSBoundParameters.ContainsKey('AppliedHooks') -and
        ($value -is [System.Collections.IDictionary]))
    {
      $merged[$key] = Merge-HookEntries -Current $existing -Sample $value -Applied $AppliedHooks
      continue
    }

    $bothAreMaps = ($value -is [System.Collections.IDictionary]) -and
                   ($existing -is [System.Collections.IDictionary])

    if ($bothAreMaps)
    {
      foreach ($childKey in $value.Keys)
      {
        $existing[$childKey] = $value[$childKey]
      }
    }
    else
    {
      $merged[$key] = $value
    }
  }

  return $merged
}

function Convert-SettingsLinkToFile
{
  <#
  .SYNOPSIS
  Replace a settings symlink with a regular file holding the same content.

  .DESCRIPTION
  For a tool that moves from linking its settings file to merging into it.
  Merged into through the link, the repository's file would receive the
  machine's state. The link's target is left in place. A link whose target
  no longer exists — the repository stopped carrying the linked file — is
  replaced by FallbackContent. A regular file and a missing path are left
  alone.

  .OUTPUTS
  'converted' or 'noop'.
  #>
  param(
    [Parameter(Mandatory)][string]$Path,
    [Parameter(Mandatory)][AllowEmptyString()][string]$FallbackContent
  )

  $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
  if ($null -eq $item -or -not $item.LinkType) { return 'noop' }

  $target = @($item.Target)[0]
  if (-not [IO.Path]::IsPathRooted($target)) { $target = Join-Path (Split-Path -Parent $Path) $target }
  $content = if (Test-Path -LiteralPath $target -PathType Leaf) {
    Get-Content -LiteralPath $target -Raw
  } else {
    $FallbackContent
  }

  Remove-Item -LiteralPath $Path -Force
  Set-Content -LiteralPath $Path -Value $content -NoNewline -Encoding UTF8
  return 'converted'
}

function Read-HooksRecord
{
  <#
  .SYNOPSIS
  The hooks the previous apply wrote, or an empty set when there is no record
  or it is not a JSON object. An empty record keeps every hook the sample does
  not carry, which loses nothing.
  #>
  param([string]$Path)

  if (-not (Test-Path -LiteralPath $Path)) { return @{} }
  try
  {
    $record = ConvertTo-HashtableDeep -InputObject (Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -ErrorAction Stop)
  }
  catch
  {
    Write-DotfileWarn "unreadable hooks record, treated as empty: $Path"
    return @{}
  }
  if ($record -isnot [System.Collections.IDictionary]) { return @{} }
  return $record
}

function Write-HooksRecord
{
  <#
  .SYNOPSIS
  Remember the sample's hooks, so a later apply can tell a hook the sample has
  retired from one that someone added by hand. Writes only when the record changes.
  #>
  param([string]$Path, [Parameter(Mandatory)]$Sample)

  if (-not $Path) { return }
  $hooks = if ($Sample.PSObject.Properties.Name -contains 'hooks') { $Sample.hooks } else { @{} }
  $text = ConvertTo-CanonicalJson -InputObject $hooks
  $same = (Test-Path -LiteralPath $Path) -and
          ((ConvertTo-CanonicalJson -InputObject (Read-HooksRecord -Path $Path)) -eq $text)
  if ($same) { return }
  $parent = Split-Path -Parent $Path
  if ($parent -and -not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
  Set-Content -LiteralPath $Path -Value (($hooks | ConvertTo-Json -Depth 20)) -Encoding UTF8
}

function Get-HookCommandShape
{
  # A command with its spacing, quotes and slash direction taken out, so two spellings of one command meet.
  param([string]$Command)
  return (($Command -replace '[''"]', '' -replace '\\', '/' -replace '\s+', ' ').Trim())
}

function Write-NearCopyWarnings
{
  <#
  .SYNOPSIS
  Warn about a hook that stays beside a sample or an old repository hook it only respells.

  .DESCRIPTION
  A hand-edited copy of a repository hook is not the repository's hook by
  identity, so it stays, and the original runs beside it. The warning names the
  copy so it can be removed by hand.
  #>
  param([Parameter(Mandatory)]$Merged, [Parameter(Mandatory)]$Sample, $Legacy = @{})

  if ($Sample.PSObject.Properties.Name -notcontains 'hooks') { return }
  $sampleHooks = ConvertTo-HashtableDeep -InputObject $Sample.hooks
  $mergedHooks = $Merged['hooks']
  if (($null -eq $sampleHooks) -or ($null -eq $mergedHooks)) { return }
  foreach ($event in $mergedHooks.Keys)
  {
    $exact = Get-HookEntryKeys -Groups $(if ($sampleHooks.Contains($event)) { $sampleHooks[$event] } else { @() })
    $shapeGroups = @($(if ($sampleHooks.Contains($event)) { $sampleHooks[$event] } else { @() })) + @($(if ($Legacy.Contains($event)) { $Legacy[$event] } else { @() }))
    $shapes = @(foreach ($group in $shapeGroups)
    {
      foreach ($hook in @($group['hooks'])) { if ($hook.Contains('command')) { Get-HookCommandShape -Command $hook['command'] } }
    })
    foreach ($group in @($mergedHooks[$event]))
    {
      if ($group -isnot [System.Collections.IDictionary] -or -not $group.Contains('hooks')) { continue }
      foreach ($hook in @($group['hooks']))
      {
        if (($hook -isnot [System.Collections.IDictionary]) -or -not $hook.Contains('command')) { continue }
        if ($exact.Contains((Get-HookEntryKey -Group $group -Hook $hook))) { continue }
        if ($shapes -contains (Get-HookCommandShape -Command $hook['command']))
        {
          Write-DotfileWarn "kept hook respells a repository hook, so both run: [$event] $($hook['command'])"
        }
      }
    }
  }
}

function Update-JsonSettingsFile
{
  <#
  .SYNOPSIS
  Merge a sample JSON file into a settings file, writing only when it changes.

  .DESCRIPTION
  A settings file that the merge leaves structurally equal is not rewritten,
  so re-running a setup is a no-op. Before a rewrite the previous file is
  copied to <path>.bak.<timestamp>; the backup is never deleted. A missing
  settings file and its directory are created. The caller must have
  dot-sourced lib/_lib.ps1 for the Write-Dotfile* messages.

  .OUTPUTS
  'noop' or 'merged'.
  #>
  param(
    [Parameter(Mandatory)][string]$SettingsPath,
    [Parameter(Mandatory)][string]$SamplePath,
    [string[]]$ProtectedKeys = @(),
    # Where the sample's hooks are remembered between applies; when given, a hook added by hand stays.
    [string]$HooksRecordPath,
    # Hooks that older versions of the repository wrote: they count as the repository's on every apply, record or not.
    [string]$LegacyHooksPath
  )

  $sample = Get-Content -LiteralPath $SamplePath -Raw | ConvertFrom-Json
  $current = if (Test-Path -LiteralPath $SettingsPath) {
    Get-Content -LiteralPath $SettingsPath -Raw | ConvertFrom-Json
  } else {
    $null
  }

  # The hooks older versions of the repository wrote count as the repository's on every apply, record or not:
  # an apply made before this list existed has a record without them.
  $legacy = if ($HooksRecordPath -and $LegacyHooksPath -and (Test-Path -LiteralPath $LegacyHooksPath)) { Read-HooksRecord -Path $LegacyHooksPath } else { @{} }

  $mergeArguments = @{ Current = $current; Sample = $sample; ProtectedKeys = $ProtectedKeys }
  if ($HooksRecordPath) {
    $applied = Read-HooksRecord -Path $HooksRecordPath
    if ($legacy.Count -gt 0) {
      foreach ($event in $legacy.Keys) {
        $groups = [System.Collections.ArrayList]::new()
        if ($applied.Contains($event)) { foreach ($group in @($applied[$event])) { [void]$groups.Add($group) } }
        foreach ($group in @($legacy[$event])) { [void]$groups.Add($group) }
        $applied[$event] = $groups.ToArray()
      }
    }
    $mergeArguments['AppliedHooks'] = $applied
  }
  $merged = Merge-JsonSettings @mergeArguments

  if ($HooksRecordPath) { Write-NearCopyWarnings -Merged $merged -Sample $sample -Legacy $legacy }

  $unchanged = ($null -ne $current) -and
               ((ConvertTo-CanonicalJson -InputObject $current) -eq
                (ConvertTo-CanonicalJson -InputObject $merged))
  if ($unchanged) {
    Write-HooksRecord -Path $HooksRecordPath -Sample $sample
    Write-DotfileOk "noop  $SettingsPath"
    return 'noop'
  }

  if (Test-Path -LiteralPath $SettingsPath) {
    $bak = "$SettingsPath.bak.$(Get-Date -Format yyyyMMddHHmmss)"
    Copy-Item -LiteralPath $SettingsPath -Destination $bak
    Write-DotfileWarn "backup $SettingsPath -> $bak"
  }
  $parent = Split-Path -Parent $SettingsPath
  if (-not (Test-Path -LiteralPath $parent)) {
    New-Item -ItemType Directory -Path $parent -Force | Out-Null
  }
  Set-Content -LiteralPath $SettingsPath -Value ($merged | ConvertTo-Json -Depth 20) -Encoding UTF8 -ErrorAction Stop
  Write-HooksRecord -Path $HooksRecordPath -Sample $sample
  Write-DotfileOk "merged $SettingsPath"
  return 'merged'
}
