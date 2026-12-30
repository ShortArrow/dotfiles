BeforeAll {
    # The script reads config.yaml and ignore-local.txt from beside itself, so
    # each case runs a copy placed in a folder of its own. -NoReload keeps it
    # from talking to a window manager.
    function New-Source([string[]]$Config, [string[]]$Ignore) {
        $dir = Join-Path $TestDrive ([guid]::NewGuid())
        New-Item -ItemType Directory -Path $dir | Out-Null
        Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'Merge-GlazewmConfig.ps1') -Destination $dir
        [IO.File]::WriteAllLines((Join-Path $dir 'config.yaml'), $Config)
        if ($null -ne $Ignore) { [IO.File]::WriteAllLines((Join-Path $dir 'ignore-local.txt'), $Ignore) }
        $dir
    }

    function Invoke-Merge([string]$Source, [string]$Destination) {
        & (Join-Path $Source 'Merge-GlazewmConfig.ps1') -Destination $Destination -NoReload 6> $null
    }

    $script:shared = @(
        'window_rules:'
        '  - match:'
        '      # LOCAL-IGNORES'
        "      - window_title: { regex: 'x' }"
    )
}

Describe 'Merge-GlazewmConfig.ps1' {
    BeforeEach {
        $script:destination = Join-Path $TestDrive "$([guid]::NewGuid())/config.yaml"
    }

    It 'puts one rule per named process where the marker was, at the marker''s indentation' {
        $source = New-Source $shared @('# a comment', '', '  one.exe  ', 'two')

        Invoke-Merge $source $destination

        Get-Content -LiteralPath $destination | Should -Be @(
            'window_rules:'
            '  - match:'
            "      - window_process: { equals: 'one.exe' }"
            "      - window_process: { equals: 'two' }"
            "      - window_title: { regex: 'x' }"
        )
    }

    It 'drops the marker and adds nothing when there is no ignore-local.txt' {
        $source = New-Source $shared $null

        Invoke-Merge $source $destination

        Get-Content -LiteralPath $destination | Should -Be @(
            'window_rules:'
            '  - match:'
            "      - window_title: { regex: 'x' }"
        )
    }

    It 'writes a process name that holds a quote as YAML reads it back' {
        $source = New-Source $shared @("it's.exe")

        Invoke-Merge $source $destination

        Get-Content -LiteralPath $destination | Should -Contain "      - window_process: { equals: 'it''s.exe' }"
    }

    It 'stops without writing when the shared config has no marker' {
        $source = New-Source @('window_rules: []') @('one.exe')

        { Invoke-Merge $source $destination } | Should -Throw '*LOCAL-IGNORES*'
        $destination | Should -Not -Exist
    }

    It 'replaces a destination that is a link instead of writing through it' {
        $source = New-Source $shared @('one.exe')
        $linked = Join-Path $TestDrive "$([guid]::NewGuid()).yaml"
        Set-Content -LiteralPath $linked -Value 'the old target'
        New-Item -ItemType Directory -Path (Split-Path -Parent $destination) | Out-Null
        New-Item -ItemType SymbolicLink -Path $destination -Target $linked | Out-Null

        Invoke-Merge $source $destination

        (Get-Item -LiteralPath $destination).LinkType | Should -BeNullOrEmpty
        Get-Content -LiteralPath $linked | Should -Be 'the old target'
    }

    It 'reads the shared config from the repository when run through a link' {
        $source = New-Source $shared @('one.exe')
        $elsewhere = Join-Path $TestDrive ([guid]::NewGuid())
        New-Item -ItemType Directory -Path $elsewhere | Out-Null
        $link = Join-Path $elsewhere 'Merge-GlazewmConfig.ps1'
        New-Item -ItemType SymbolicLink -Path $link -Target (Join-Path $source 'Merge-GlazewmConfig.ps1') | Out-Null

        & $link -Destination $destination -NoReload 6> $null

        Get-Content -LiteralPath $destination | Should -Contain "      - window_process: { equals: 'one.exe' }"
    }

    It 'stops with the missing path when the shared config is not there' {
        $source = New-Source $shared @('one.exe')
        Remove-Item -LiteralPath (Join-Path $source 'config.yaml')

        { Invoke-Merge $source $destination } | Should -Throw '*Base config not found*config.yaml*'
        $destination | Should -Not -Exist
    }

    It 'reports where it wrote and how many ignores it spliced in (<Count> -> <Tail>)' -TestCases @(
        @{ Count = 0; Ignore = $null;               Tail = '(0 local ignores)' }
        @{ Count = 1; Ignore = @('one.exe');        Tail = '(1 local ignore)' }
        @{ Count = 2; Ignore = @('one.exe', 'two'); Tail = '(2 local ignores)' }
    ) {
        $source = New-Source $shared $Ignore

        $report = & (Join-Path $source 'Merge-GlazewmConfig.ps1') -Destination $destination -NoReload 6>&1 | Out-String

        $report.Trim() | Should -BeExactly "wrote $destination $Tail"
    }

    Context 'reloading the window manager' {
        BeforeEach {
            # A function outranks any glazewm.exe on PATH, so a real window
            # manager is never asked to reload.
            $global:GlazewmCalls = @()
            function global:glazewm { $global:GlazewmCalls += , @($args) }
        }

        AfterEach {
            Remove-Item -LiteralPath Function:\glazewm -ErrorAction SilentlyContinue
            Remove-Variable -Name GlazewmCalls -Scope Global -ErrorAction SilentlyContinue
        }

        It 'asks a running window manager to reload the config it just wrote' {
            $source = New-Source $shared @('one.exe')

            $report = & (Join-Path $source 'Merge-GlazewmConfig.ps1') -Destination $destination 6>&1 | Out-String

            $global:GlazewmCalls.Count | Should -Be 1
            $global:GlazewmCalls[0] | Should -Be @('command', 'wm-reload-config')
            $report | Should -MatchExactly '(?m)^reloaded\s*$'
        }

        It 'does not call the window manager when -NoReload is given' {
            $source = New-Source $shared @('one.exe')

            Invoke-Merge $source $destination

            $global:GlazewmCalls.Count | Should -Be 0
        }

        It 'keeps the written config and says so when the window manager is not running' {
            function global:glazewm { throw 'not running' }
            $source = New-Source $shared @('one.exe')

            $report = & (Join-Path $source 'Merge-GlazewmConfig.ps1') -Destination $destination 6>&1 | Out-String

            $report | Should -Match 'not reloaded'
            Get-Content -LiteralPath $destination | Should -Contain "      - window_process: { equals: 'one.exe' }"
        }
    }
}
