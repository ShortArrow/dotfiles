#!pwsh

<#
.SYNOPSIS
  What goes in the mise bin farm for one tool, and what a farm entry points at.

.DESCRIPTION
  An exe gets a symlink. A tool whose real entry point is a batch file — an
  npm package's .cmd, gradle's .bat — gets a one-line .cmd wrapper instead:
  a symlink named .exe to a batch file is rejected by the loader, and
  leaving such a tool on its shim makes mise launch it under a PATH holding
  every install directory, which cmd.exe drops once past 8191 characters.

  An exe with a DLL beside it gets no entry and stays on its shim: started
  through a link, Windows looks for the exe's DLLs in the farm, where there
  are none — a JDK's java.exe stops at a "jli.dll was not found" dialog.

  What a sync writes depends on neither the folder it runs in nor on
  anything a previous sync did not leave a copy of: the bin paths come from
  the global mise configuration (Get-GlobalBinPath), and before a sync
  changes anything the farm's files are copied aside (Backup-Farm), where
  Restore-FarmBackup puts every one of them back.
#>

$script:FarmWrapperPattern = '^@"(?<target>[^"]+)" %\*$'

function Find-FarmTarget {
    <#
    .SYNOPSIS
      The tool's executable in the first bin path that holds one, as `mise which` picks it.

    .DESCRIPTION
      Within one bin path an .exe comes first, then the extensionless script
      npm installs, then .cmd and .bat. $null when no bin path holds the tool.
    #>
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string[]]$BinPath
    )
    foreach ($dir in $BinPath) {
        foreach ($file in "$Name.exe", $Name, "$Name.cmd", "$Name.bat") {
            $path = Join-Path $dir $file
            if (Test-Path -LiteralPath $path -PathType Leaf) { return $path }
        }
    }
    $null
}

function Resolve-FarmEntry {
    <#
    .SYNOPSIS
      The farm entry for a tool: File (name in the farm), Kind (Link or Wrapper) and Target.

    .DESCRIPTION
      Target is what `mise which` reports. An .exe is linked under the shim's
      name, unless its directory holds a DLL: then $null, and the tool stays
      on its shim. A .cmd or .bat is wrapped as is; an extensionless script
      is wrapped through its sibling .cmd, else .bat; $null when cmd.exe has
      nothing to run. Target is normalized the way Windows records a link
      target, so an unchanged entry compares equal on the next sync.
    #>
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$Target
    )
    $Target = [IO.Path]::GetFullPath($Target)
    $extension = [IO.Path]::GetExtension($Target)
    if ($extension -eq '.exe') {
        if (Get-ChildItem -LiteralPath (Split-Path $Target) -Filter '*.dll' -File | Select-Object -First 1) { return $null }
        return [pscustomobject]@{ File = "$Name.exe"; Kind = 'Link'; Target = $Target }
    }
    $runnable = if ($extension -in '.cmd', '.bat') { $Target }
        elseif (-not $extension) {
            "$Target.cmd", "$Target.bat" | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
        }
    if (-not $runnable) { return $null }
    [pscustomobject]@{ File = "$Name.cmd"; Kind = 'Wrapper'; Target = $runnable }
}

function New-FarmWrapperText {
    <# .SYNOPSIS The wrapper's single line: run Target with every argument. #>
    param([Parameter(Mandatory)][string]$Target)
    "@`"$Target`" %*"
}

function Get-FarmEntryTarget {
    <#
    .SYNOPSIS
      What a farm entry points at: a symlink's target, or the path a wrapper runs; $null for anything else.
    #>
    param([Parameter(Mandatory)][IO.FileSystemInfo]$Item)
    if ($Item.LinkType) { return @($Item.Target)[0] }
    $line = Get-Content -LiteralPath $Item.FullName -TotalCount 1 -ErrorAction SilentlyContinue
    if ($line -match $script:FarmWrapperPattern) { return $Matches.target }
    $null
}

function Get-GlobalBinPath {
    <#
    .SYNOPSIS
      The bin paths of the global mise configuration, whatever folder the caller is in.

    .DESCRIPTION
      `mise bin-paths` follows the configuration of the folder it runs in, so
      a project that pins another version of a tool would move that tool's
      farm entry. It runs in GlobalDir instead, the folder a shell opened at
      home sees, and the caller's folder is restored afterwards. Throws when
      mise fails, lists no path, or lists a folder that does not exist: a sync
      built on such an answer would prune entries whose tools are only
      missing from the answer.
    #>
    param([string]$GlobalDir = $HOME)
    Push-Location -LiteralPath $GlobalDir
    try {
        $paths = @(& mise bin-paths 2>$null | Where-Object { $_ })
        $code = $LASTEXITCODE
    } finally { Pop-Location }
    if ($code -ne 0) { throw "mise bin-paths failed (exit code $code); the farm is left as it is" }
    if (-not $paths) { throw 'mise bin-paths gave no bin path; the farm is left as it is' }
    $missing = @($paths | Where-Object { -not (Test-Path -LiteralPath $_ -PathType Container) })
    if ($missing) { throw "mise bin-paths listed a folder that does not exist: $($missing -join ', '); the farm is left as it is" }
    $paths
}

function Get-FarmWanted {
    <#
    .SYNOPSIS
      The farm entries the shims directory calls for, by file name.

    .DESCRIPTION
      One entry per shim whose tool is found in BinPath and can go in the
      farm (see Resolve-FarmEntry); a name matching an Exclude pattern gets none.
    #>
    param(
        [Parameter(Mandatory)][string]$ShimsDir,
        [Parameter(Mandatory)][string[]]$BinPath,
        [string[]]$Exclude = @()
    )
    $wanted = @{}
    foreach ($shim in Get-ChildItem -LiteralPath $ShimsDir -Filter '*.exe') {
        $name = $shim.BaseName
        if ($Exclude | Where-Object { $name -like $_ }) { continue }
        $target = Find-FarmTarget -Name $name -BinPath $BinPath
        if (-not $target) { continue }
        $entry = Resolve-FarmEntry -Name $name -Target $target
        if ($entry) { $wanted[$entry.File] = $entry }
    }
    $wanted
}

function Get-FarmChanges {
    <#
    .SYNOPSIS
      What a sync would do to the farm, without doing it: Create, Update and Prune, and Any.

    .DESCRIPTION
      Create: wanted entries the farm lacks. Update: entries whose target
      differs. Prune: farm files nobody wants any more.
    #>
    param(
        [Parameter(Mandatory)][string]$Farm,
        [Parameter(Mandatory)][hashtable]$Wanted
    )
    $create = @(); $update = @(); $prune = @()
    foreach ($entry in $Wanted.Values | Sort-Object File) {
        $existing = Get-Item -LiteralPath (Join-Path $Farm $entry.File) -ErrorAction SilentlyContinue
        if (-not $existing) { $create += $entry }
        elseif ((Get-FarmEntryTarget $existing) -ne $entry.Target) { $update += $entry }
    }
    if (Test-Path -LiteralPath $Farm -PathType Container) {
        $prune = @(Get-ChildItem -LiteralPath $Farm -File | Where-Object { -not $Wanted.ContainsKey($_.Name) })
    }
    [pscustomobject]@{
        Create = $create; Update = $update; Prune = $prune
        Any = [bool]($create.Count + $update.Count + $prune.Count)
    }
}

function Assert-FarmPlan {
    <#
    .SYNOPSIS
      Throws when the plan would remove files and leave the farm with none.

    .DESCRIPTION
      A plan that empties the farm means the wanted list is wrong far more
      often than every tool has gone, so a sync stops there. Emptying a farm
      on purpose is done by hand.

      A plan that prunes more than half of the farm's files stops too, unless
      AllowLargePrune is given. A partial answer from mise (one of two
      versions listed) prunes the entries of what it left out and looks
      like any other sync, so the share is the only signal there is. An upgrade
      or an uninstall touches the entries of the tools concerned, a small
      part of the farm, and half leaves room for a clean-up that is larger
      than that; a bigger one is confirmed with the switch.
    #>
    param(
        [Parameter(Mandatory)][string]$Farm,
        [Parameter(Mandatory)]$Changes,
        [switch]$AllowLargePrune
    )
    $existing = if (Test-Path -LiteralPath $Farm -PathType Container) { @(Get-ChildItem -LiteralPath $Farm -File).Count } else { 0 }
    $prune = @($Changes.Prune).Count
    $left = $existing - $prune + @($Changes.Create).Count
    if ($prune -gt 0 -and $left -eq 0) {
        throw "the plan removes every file of the farm ($existing) and leaves none; the farm is left as it is"
    }
    if (-not $AllowLargePrune -and $existing -gt 0 -and $prune * 2 -gt $existing) {
        throw "the plan would prune $prune of $existing files of the farm, more than half, which an answer from mise that lists only some of the installed versions would also cause; the farm is left as it is. Check the bin paths, then run again with -AllowLargePrune if the plan is right"
    }
}

function Invoke-FarmChanges {
    <# .SYNOPSIS Write what Get-FarmChanges planned; returns the Created, Updated and Pruned counts. #>
    param(
        [Parameter(Mandatory)][string]$Farm,
        [Parameter(Mandatory)]$Changes
    )
    New-Item -ItemType Directory -Path $Farm -Force | Out-Null
    foreach ($entry in @($Changes.Create) + @($Changes.Update)) {
        if (-not $entry) { continue }
        $path = Join-Path $Farm $entry.File
        if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
        if ($entry.Kind -eq 'Link') {
            New-Item -ItemType SymbolicLink -Path $path -Target $entry.Target | Out-Null
        } else {
            Set-Content -LiteralPath $path -Value (New-FarmWrapperText -Target $entry.Target) -Encoding ascii
        }
    }
    foreach ($item in @($Changes.Prune)) {
        if ($item) { Remove-Item -LiteralPath $item.FullName -Force }
    }
    [pscustomobject]@{ Created = @($Changes.Create).Count; Updated = @($Changes.Update).Count; Pruned = @($Changes.Prune).Count }
}

function Copy-FarmEntry {
    <# .SYNOPSIS Copy one farm entry: a link stays a link to the same target, a file is copied. #>
    param(
        [Parameter(Mandatory)][IO.FileSystemInfo]$Item,
        [Parameter(Mandatory)][string]$Destination
    )
    if ($Item.LinkType) {
        New-Item -ItemType SymbolicLink -Path $Destination -Target (@($Item.Target)[0]) | Out-Null
    } else {
        Copy-Item -LiteralPath $Item.FullName -Destination $Destination
    }
}

function Get-FarmBackup {
    <# .SYNOPSIS The backups of a farm made by Backup-Farm, newest first. #>
    param([Parameter(Mandatory)][string]$Farm)
    $parent = Split-Path $Farm -Parent
    $leaf = Split-Path $Farm -Leaf
    if (-not (Test-Path -LiteralPath $parent)) { return @() }
    @(Get-ChildItem -LiteralPath $parent -Directory |
            Where-Object { $_.Name -match ('^' + [regex]::Escape($leaf) + '\.bak-\d{8}-\d{6}-\d{3}$') } |
            Sort-Object Name -Descending | ForEach-Object FullName)
}

function Backup-Farm {
    <#
    .SYNOPSIS
      Copy every file of the farm into a sibling folder; its path, or $null when there is nothing to copy.

    .DESCRIPTION
      The copy goes next to the farm, not inside it, so it is never on PATH.
      It is a copy and not a rename, which would leave the farm missing while
      the sync runs. The files are copied to a folder whose name is not a
      backup's, and renamed once every one is in: a copy that fails midway
      leaves nothing a restore could pick. Throws when the backup is not
      there at the end. Of the other backups, the newest Keep - 1 stay (this
      one is the Keep-th), so this run's backup is never the one deleted,
      whatever the other names say; nothing else is deleted.
    #>
    param(
        [Parameter(Mandatory)][string]$Farm,
        [int]$Keep = 3
    )
    if (-not (Test-Path -LiteralPath $Farm -PathType Container)) { return $null }
    $items = @(Get-ChildItem -LiteralPath $Farm -File -Force)
    if (-not $items) { return $null }
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss-fff'
    $backup = "$Farm.bak-$stamp"
    $partial = "$Farm.bak-partial-$stamp"
    if ((Test-Path -LiteralPath $backup) -or (Test-Path -LiteralPath $partial)) { throw "a backup of this name exists already: $backup" }
    New-Item -ItemType Directory -Path $partial | Out-Null
    try {
        foreach ($item in $items) { Copy-FarmEntry -Item $item -Destination (Join-Path $partial $item.Name) }
        Move-Item -LiteralPath $partial -Destination $backup
        if (-not (Test-Path -LiteralPath $backup -PathType Container)) { throw "the backup was not made: $backup" }
    } catch {
        Remove-Item -LiteralPath $partial -Recurse -Force -ErrorAction SilentlyContinue
        throw
    }
    $current = [IO.Path]::GetFullPath($backup)
    Get-FarmBackup -Farm $Farm | Where-Object { [IO.Path]::GetFullPath($_) -ne $current } |
        Select-Object -Skip ([Math]::Max($Keep - 1, 0)) | ForEach-Object { Remove-Item -LiteralPath $_ -Recurse -Force }
    $backup
}

function Restore-FarmBackup {
    <#
    .SYNOPSIS
      Put the farm back to a backup's files: PreviousKept (the farm as it was) and Restored.

    .DESCRIPTION
      Backup defaults to the newest one. The farm as it is now is copied
      aside first, so a restore can be undone the same way, and that copy
      prunes no older backup, so the one being restored is never the one
      deleted. Throws, leaving the farm alone, when there is no backup, when
      Backup is not one of this farm's backups (Get-FarmBackup) or when it
      holds no file. A relative Backup is taken from the caller's folder.

      When writing fails partway, the farm is put back from the copy made
      before the restore, and the error names that copy; if putting it back
      fails too, the error says so and still names the copy, which is whole.
    #>
    param(
        [Parameter(Mandatory)][string]$Farm,
        [string]$Backup
    )
    $known = @(Get-FarmBackup -Farm $Farm)
    if (-not $Backup) { $Backup = $known | Select-Object -First 1 }
    if (-not $Backup) { throw 'no farm backup to restore' }
    $resolved = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Backup)
    $wanted = $resolved.TrimEnd('\', '/')
    if (-not ($known | Where-Object { [IO.Path]::GetFullPath($_).TrimEnd('\', '/') -ieq $wanted })) {
        throw "not a backup of this farm: $resolved"
    }
    $Backup = $resolved
    if (-not (Get-ChildItem -LiteralPath $Backup -File -Force | Select-Object -First 1)) {
        throw "the backup is empty: $Backup"
    }
    $previous = Backup-Farm -Farm $Farm -Keep ([int]::MaxValue)
    New-Item -ItemType Directory -Path $Farm -Force | Out-Null
    try {
        Get-ChildItem -LiteralPath $Farm -File -Force | Remove-Item -Force
        foreach ($item in Get-ChildItem -LiteralPath $Backup -File -Force) {
            Copy-FarmEntry -Item $item -Destination (Join-Path $Farm $item.Name)
        }
    } catch {
        $reason = $_.Exception.Message
        try {
            Get-ChildItem -LiteralPath $Farm -File -Force | Remove-Item -Force
            if ($previous) {
                foreach ($item in Get-ChildItem -LiteralPath $previous -File -Force) {
                    Copy-FarmEntry -Item $item -Destination (Join-Path $Farm $item.Name)
                }
            }
        } catch {
            throw "restore failed ($reason) and putting the farm back failed too ($($_.Exception.Message)); the farm as it was before the restore is in $previous"
        }
        throw "restore failed ($reason); the farm was put back as it was before the restore, and that copy is kept in $previous"
    }
    [pscustomobject]@{ Restored = $Backup; PreviousKept = $previous }
}
