BeforeAll {
    . $PSScriptRoot/_lib.ps1

    # Write-Registry <text> [-Bom]: a dotfm.toml in TestDrive, LF line ends.
    function Write-Registry([string]$Text, [switch]$Bom) {
        $path = Join-Path $TestDrive "$([guid]::NewGuid()).toml"
        [IO.File]::WriteAllText($path, $Text, [Text.UTF8Encoding]::new([bool]$Bom))
        $path
    }

    # A link that points at a folder holding itself would send the clean-up of
    # the test folder round and round, taking the memory of the machine. The
    # tests that make links call this after each test: it removes every
    # directory link as the link, not as what it points at.
    function Remove-TestDriveDirectoryLinks {
        Get-ChildItem -LiteralPath $TestDrive -Force -Recurse -Depth 8 -ErrorAction SilentlyContinue |
            Where-Object { $_.LinkType -and $_.PSIsContainer } |
            ForEach-Object { [IO.Directory]::Delete($_.FullName, $false) }
    }
}

Describe 'Read-DotfileRegistry' {
    It 'declares a tool whose header is followed at once by a comment' {
        $path = Write-Registry "[tools.foo]#c`n"

        (Read-DotfileRegistry $path).Keys | Should -Contain 'foo'
    }

    It 'declares a tool whose header is the first line after a byte order mark' {
        $path = Write-Registry "[tools.foo]`n" -Bom

        (Read-DotfileRegistry $path).Keys | Should -Contain 'foo'
    }

    It 'does not declare a tool named only in a comment or a value' {
        $path = Write-Registry "# [tools.gone]`n#[[tools.gone.links]]`n[tools.other]`nnote = `"[tools.gone] # [[tools.gone.links]]`"`n"

        (Read-DotfileRegistry $path).Keys | Should -Not -Contain 'gone'
    }

    It 'keeps a # inside a quoted value' {
        $path = Write-Registry "[[tools.foo.links]]`nsrc = `"foo/a #b`"  # trailing`ndst.linux = `"`$HOME/x`"`n"

        (Read-DotfileRegistry $path)['foo'].links[0].src | Should -Be 'foo/a #b'
    }

    It 'keeps a # that follows an escaped quote inside a quoted value' {
        $path = Write-Registry "[[tools.foo.links]]`nsrc = `"foo/a\`"b#c`"  # trailing`ndst.linux = `"`$HOME/x`"`n"

        (Read-DotfileRegistry $path)['foo'].links[0].src | Should -Be 'foo/a\"b#c'
    }

    It 'reads a single-quoted platform name that holds a #' {
        $path = Write-Registry "[tools.foo]`nplatforms = ['w#x', `"linux`"]  # trailing`n"

        (Read-DotfileRegistry $path)['foo'].platforms | Should -Be 'w#x', 'linux'
    }
}

Describe 'Remove-TomlComment' {
    It 'reads <Line> as <Want>, as dotfile_registry_lines in _lib.sh does' -TestCases @(
        @{ Line = 'a = ''x"y#z''  # d'; Want = 'a = ''x"y#z''  ' }
        @{ Line = 'b = "it''s #1"  # d'; Want = 'b = "it''s #1"  ' }
    ) {
        Remove-TomlComment $Line | Should -Be $Want
    }
}

Describe 'Read-DotfileRegistry link tables' {
    It 'stops and names a registry that does not exist' {
        $missing = Join-Path $TestDrive 'absent.toml'

        { Read-DotfileRegistry $missing } | Should -Throw '*dotfm.toml not found*absent.toml*'
    }

    It 'reads a path source and one destination per operating system' {
        $path = Write-Registry "[[tools.foo.links]]`nsrc = `"foo/rc`"`ndst.windows = `"W`"`ndst.linux = `"L`"`ndst.macos = `"M`"`n"

        $link = (Read-DotfileRegistry $path)['foo'].links[0]

        $link.src_kind | Should -Be 'path'
        $link.src | Should -Be 'foo/rc'
        $link.dst['windows'] | Should -Be 'W'
        $link.dst['linux'] | Should -Be 'L'
        $link.dst['macos'] | Should -Be 'M'
    }

    It 'reads a directory source with its included names' {
        $path = Write-Registry "[[tools.foo.links]]`nsrc = { dir = `"foo/src`", include = [`"a.ps1`", 'b.ps1'] }`ndst.windows = `"W`"`n"

        $link = (Read-DotfileRegistry $path)['foo'].links[0]

        $link.src_kind | Should -Be 'expand'
        $link.src_dir | Should -Be 'foo/src'
        $link.include | Should -Be 'a.ps1', 'b.ps1'
    }

    It 'keeps each links table of one tool as its own link' {
        $path = Write-Registry "[[tools.foo.links]]`nsrc = `"a`"`n[[tools.foo.links]]`nsrc = `"b`"`n"

        (Read-DotfileRegistry $path)['foo'].links.src | Should -Be 'a', 'b'
    }

    It 'stops at a line of a links table it cannot read, and quotes the line' {
        $path = Write-Registry "[[tools.foo.links]]`nmode = 420`n"

        { Read-DotfileRegistry $path } | Should -Throw "*cannot parse line for tool 'foo'*mode = 420*"
    }

    It 'stops at a single-quoted src, which lib/_lib.sh passes over' {
        $path = Write-Registry "[[tools.foo.links]]`nsrc = 'foo/rc'`n"

        { Read-DotfileRegistry $path } | Should -Throw '*cannot parse line*'
    }

    It 'passes over the keys of a <Header> table' -TestCases @(
        @{ Header = '[tools.foo.doctor]' }
        @{ Header = '[tools.foo.script]' }
        @{ Header = '[[tools.foo.post_apply]]' }
    ) {
        $path = Write-Registry "[[tools.foo.links]]`nsrc = `"a`"`n$Header`nrun = `"x`"`n"

        $links = (Read-DotfileRegistry $path)['foo'].links

        $links.Count | Should -Be 1
        $links[0].src | Should -Be 'a'
    }
}

Describe 'Expand-DotfileVars' {
    BeforeEach {
        $saved = @{}
        foreach ($name in 'USERPROFILE', 'HOME', 'APPDATA', 'LOCALAPPDATA', 'XDG_CONFIG_HOME') {
            $saved[$name] = [Environment]::GetEnvironmentVariable($name)
        }
        $env:USERPROFILE = Join-Path $TestDrive 'home'
        $env:HOME = Join-Path $TestDrive 'unix-home'
        $env:APPDATA = Join-Path $TestDrive 'roaming'
        $env:LOCALAPPDATA = Join-Path $TestDrive 'local'
        $env:XDG_CONFIG_HOME = $null
    }

    AfterEach {
        foreach ($name in $saved.Keys) {
            [Environment]::SetEnvironmentVariable($name, $saved[$name])
        }
    }

    It 'reads <Path> as <Want>, T: standing for the test folder' -TestCases @(
        @{ Path = '$HOME/.vimrc'; Want = 'T:\home/.vimrc' }
        @{ Path = '$USERPROFILE/x'; Want = 'T:\home/x' }
        @{ Path = '$APPDATA/Code'; Want = 'T:\roaming/Code' }
        @{ Path = '$LOCALAPPDATA/nvim'; Want = 'T:\local/nvim' }
        @{ Path = '$XDG_CONFIG_HOME/git'; Want = 'T:\home\.config/git' }
        @{ Path = '~'; Want = 'T:\home' }
        @{ Path = '~/x'; Want = 'T:\home\x' }
        @{ Path = '~\x'; Want = 'T:\home\x' }
        @{ Path = 'C:/plain/~/x'; Want = 'C:/plain/~/x' }
    ) {
        Expand-DotfileVars $Path | Should -Be $Want.Replace('T:', $TestDrive)
    }

    It 'reads $XDG_CONFIG_HOME from the environment when it is set' {
        $env:XDG_CONFIG_HOME = 'X:\xdg'

        Expand-DotfileVars '$XDG_CONFIG_HOME/git' | Should -Be 'X:\xdg/git'
    }

    It 'falls back to HOME where USERPROFILE is not set' {
        $env:USERPROFILE = $null

        Expand-DotfileVars '$HOME/x' | Should -Be "$TestDrive\unix-home/x"
        Expand-DotfileVars '~/x' | Should -Be "$TestDrive\unix-home\x"
    }

    It 'leaves a variable in place where the environment has no value for it' {
        $env:APPDATA = $null

        Expand-DotfileVars '$APPDATA/Code' | Should -Be '$APPDATA/Code'
    }
}

Describe 'New-DotfileSymlink' {
    BeforeAll {
        function Get-LinkTarget([string]$Path) { (Get-Item -LiteralPath $Path -Force).Target }
        Mock Write-Host {}
    }

    BeforeEach {
        $root = Join-Path $TestDrive ([guid]::NewGuid())
        New-Item -ItemType Directory $root | Out-Null
        $source = Join-Path $root 'source.txt'
        Set-Content -LiteralPath $source -Value 'source'
    }

    AfterEach {
        Remove-TestDriveDirectoryLinks
    }

    It 'stops and names a source that does not exist' {
        $destination = Join-Path $root 'link.txt'

        { New-DotfileSymlink (Join-Path $root 'absent') $destination } | Should -Throw '*source does not exist*absent*'
        Test-Path -LiteralPath $destination | Should -BeFalse
    }

    It 'creates the link, and the folders above it' {
        $destination = Join-Path $root 'deep/er/link.txt'

        New-DotfileSymlink $source $destination | Should -Be 'created'

        Get-LinkTarget $destination | Should -Be $source
    }

    It 'links a folder as a folder' {
        $folder = Join-Path $root 'folder'
        New-Item -ItemType Directory $folder | Out-Null
        Set-Content -LiteralPath (Join-Path $folder 'inside.txt') -Value 'inside'
        $destination = Join-Path $root 'folder-link'

        New-DotfileSymlink $folder $destination | Should -Be 'created'

        Get-Content -LiteralPath (Join-Path $destination 'inside.txt') | Should -Be 'inside'
    }

    It 'leaves a link that already points at the source' {
        $destination = Join-Path $root 'link.txt'
        New-DotfileSymlink $source $destination | Out-Null
        # A link made again gets the current time, and NTFS gives a file deleted
        # and recreated at once its old creation time, so the write time is the
        # marker: set far in the past, it survives only if the link is untouched.
        # Windows PowerShell 5.1 writes that time to the link's target instead,
        # so there the creation time stays the marker.
        $marker = if ($PSVersionTable.PSVersion.Major -ge 6) { 'LastWriteTimeUtc' } else { 'CreationTimeUtc' }
        $past = [datetime]::new(2001, 1, 1, 0, 0, 0, [DateTimeKind]::Utc)
        if ($marker -eq 'LastWriteTimeUtc') { (Get-Item -LiteralPath $destination -Force).LastWriteTimeUtc = $past }
        $before = (Get-Item -LiteralPath $destination -Force).$marker

        New-DotfileSymlink $source $destination | Should -Be 'noop'

        (Get-Item -LiteralPath $destination -Force).$marker | Should -Be $before
    }

    It 'repoints a link to another file, and keeps that file' {
        $other = Join-Path $root 'other.txt'
        Set-Content -LiteralPath $other -Value 'other'
        $destination = Join-Path $root 'link.txt'
        New-DotfileSymlink $other $destination | Out-Null

        New-DotfileSymlink $source $destination | Should -Be 'replaced'

        Get-LinkTarget $destination | Should -Be $source
        Get-Content -LiteralPath $other | Should -Be 'other'
    }

    It 'repoints a link to another folder, and keeps what that folder holds' {
        $other = Join-Path $root 'other'
        New-Item -ItemType Directory $other | Out-Null
        Set-Content -LiteralPath (Join-Path $other 'kept.txt') -Value 'kept'
        $destination = Join-Path $root 'link'
        New-DotfileSymlink $other $destination | Out-Null

        New-DotfileSymlink $source $destination | Should -Be 'replaced'

        Get-LinkTarget $destination | Should -Be $source
        Get-Content -LiteralPath (Join-Path $other 'kept.txt') | Should -Be 'kept'
    }

    It 'moves an ordinary file aside under a dated name before linking' {
        $destination = Join-Path $root 'config.txt'
        Set-Content -LiteralPath $destination -Value 'mine'

        New-DotfileSymlink $source $destination | Should -Be 'replaced'

        Get-LinkTarget $destination | Should -Be $source
        $backups = @(Get-ChildItem -LiteralPath $root -Filter 'config.txt.bak.*')
        $backups.Count | Should -Be 1
        $backups[0].Name | Should -Match '^config\.txt\.bak\.\d{14}$'
        Get-Content -LiteralPath $backups[0].FullName | Should -Be 'mine'
    }
}

Describe 'Set-DotfileLinks' {
    BeforeAll {
        Mock Write-Host {}
    }

    BeforeEach {
        $root = Join-Path $TestDrive ([guid]::NewGuid())
        $out = (Join-Path $root 'out') -replace '\\', '/'
        New-Item -ItemType Directory (Join-Path $root 'demo/src') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $root 'demo/rc') -Value 'rc'
        Set-Content -LiteralPath (Join-Path $root 'demo/src/a.ps1') -Value 'a'
        Set-Content -LiteralPath (Join-Path $root 'demo/src/b.ps1') -Value 'b'
        Set-Content -LiteralPath (Join-Path $root 'demo/src/c.ps1') -Value 'c'

        # A source that is empty, unread or spelled as the dotfiles folder makes
        # Set-DotfileLinks link that folder, and a destination inside it then
        # points at its own parent: the run never ends and takes the memory of the
        # machine. Refuse any link whose destination lies under its source, so
        # such a break ends as a failed test in seconds.
        $realLink = Get-Command New-DotfileSymlink -CommandType Function
        Mock New-DotfileSymlink { & $realLink @PesterBoundParameters }
        Mock New-DotfileSymlink {
            throw 'refused: the destination lies under the source'
        } -ParameterFilter {
            [IO.Path]::GetFullPath($Destination).StartsWith(([IO.Path]::GetFullPath("$Source/")).TrimEnd('\') + '\', 'OrdinalIgnoreCase')
        }

        function Set-Registry([string]$Text) {
            [IO.File]::WriteAllText((Join-Path $root 'dotfm.toml'), $Text, [Text.UTF8Encoding]::new($false))
        }
    }

    AfterEach {
        Remove-TestDriveDirectoryLinks
    }

    It 'stops and names a tool the registry does not declare' {
        Set-Registry "[tools.other]`n"

        { Set-DotfileLinks demo $root } | Should -Throw "*tool 'demo' not found*"
    }

    It 'links a path source to its Windows destination' {
        Set-Registry "[[tools.demo.links]]`nsrc = `"demo/rc`"`ndst.windows = `"$out/rc`"`n"

        Set-DotfileLinks demo $root

        Get-Content -LiteralPath "$out/rc" | Should -Be 'rc'
        (Get-Item -LiteralPath "$out/rc" -Force).LinkType | Should -Be 'SymbolicLink'
    }

    It 'links each included name of a directory source, and no other' {
        Set-Registry "[[tools.demo.links]]`nsrc = { dir = `"demo/src`", include = [`"a.ps1`", `"b.ps1`"] }`ndst.windows = `"$out`"`n"
        # A registry read as a path source with no path would link the folder
        # holding the destination to itself, and the run would never end: stop
        # here, before any link is made, if the reading is not a directory source.
        $read = (Read-DotfileRegistry (Join-Path $root 'dotfm.toml'))['demo'].links[0]
        $read.src_kind | Should -Be 'expand'
        $read.src_dir | Should -Be 'demo/src'

        Set-DotfileLinks demo $root

        (Get-ChildItem -LiteralPath $out).Name | Should -Be 'a.ps1', 'b.ps1'
        Get-Content -LiteralPath "$out/b.ps1" | Should -Be 'b'
    }

    It 'expands a variable in the destination before it links' {
        $saved = [Environment]::GetEnvironmentVariable('APPDATA')
        $env:APPDATA = Join-Path $root 'roaming'
        try {
            Set-Registry "[[tools.demo.links]]`nsrc = `"demo/rc`"`ndst.windows = `"`$APPDATA/rc`"`n"

            Set-DotfileLinks demo $root

            Get-Content -LiteralPath (Join-Path $root 'roaming/rc') | Should -Be 'rc'
            Test-Path -LiteralPath (Join-Path $root 'roaming/rc') | Should -BeTrue
        } finally {
            [Environment]::SetEnvironmentVariable('APPDATA', $saved)
        }
    }

    It 'passes over a link that has no Windows destination' {
        Set-Registry "[[tools.demo.links]]`nsrc = `"demo/rc`"`ndst.linux = `"$out/linux-rc`"`n[[tools.demo.links]]`nsrc = `"demo/rc`"`ndst.windows = `"$out/rc`"`n"

        Set-DotfileLinks demo $root

        (Get-ChildItem -LiteralPath $out).Name | Should -Be 'rc'
    }

    It 'makes no link for a tool whose platforms leave Windows out' {
        Set-Registry "[tools.demo]`nplatforms = [`"linux`", `"macos`"]`n[[tools.demo.links]]`nsrc = `"demo/rc`"`ndst.windows = `"$out/rc`"`n"

        Set-DotfileLinks demo $root

        Test-Path -LiteralPath $out | Should -BeFalse
    }

    It 'links a tool whose platforms name Windows' {
        Set-Registry "[tools.demo]`nplatforms = [`"linux`", `"windows`"]`n[[tools.demo.links]]`nsrc = `"demo/rc`"`ndst.windows = `"$out/rc`"`n"

        Set-DotfileLinks demo $root

        Test-Path -LiteralPath "$out/rc" | Should -BeTrue
    }

    It 'stops at a source the registry names but the folder lacks' {
        Set-Registry "[[tools.demo.links]]`nsrc = `"demo/absent`"`ndst.windows = `"$out/rc`"`n"

        { Set-DotfileLinks demo $root } | Should -Throw '*source does not exist*'
    }
}
