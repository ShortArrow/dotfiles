BeforeAll {
    $script:runner = Join-Path $PSScriptRoot 'run-local-checks.ps1'

    # A throwaway repository with one passing and one failing check, and on
    # Windows a probe that records the priority class and affinity it ran with.
    function New-Fixture {
        $repo = Join-Path $TestDrive ([guid]::NewGuid())
        New-Item -ItemType Directory -Path $repo | Out-Null
        git -C $repo init -q
        Set-Content -LiteralPath (Join-Path $repo 'ok.test.sh') -Value 'exit 0'
        Set-Content -LiteralPath (Join-Path $repo 'bad.test.sh') -Value 'exit 1'
        Set-Content -LiteralPath (Join-Path $repo 'probe.test.py') -Value @'
import ctypes, os, sys
if sys.platform == "win32":
        k = ctypes.windll.kernel32
        k.GetCurrentProcess.restype = ctypes.c_void_p
        h = ctypes.c_void_p(k.GetCurrentProcess())
        proc, system = ctypes.c_size_t(), ctypes.c_size_t()
        k.GetProcessAffinityMask(h, ctypes.byref(proc), ctypes.byref(system))
        with open(os.environ["PROBE_OUT"], "w") as f:
                f.write(f"{k.GetPriorityClass(h)} {proc.value} {system.value}")
'@
        git -C $repo add -A
        $repo
    }

    function Read-Probe([string]$Path) {
        $priority, $mask, $system = (Get-Content -LiteralPath $Path -Raw).Trim() -split ' '
        [pscustomobject]@{ Priority = [int]$priority; Mask = [uint64]$mask; System = [uint64]$system }
    }
}

Describe 'run-local-checks.ps1' {
    BeforeEach {
        $script:savedEnv = @{
            HEAVY_JOB_PRIORITY = $env:HEAVY_JOB_PRIORITY
            HEAVY_JOB_CPUS     = $env:HEAVY_JOB_CPUS
            PROBE_OUT          = $env:PROBE_OUT
        }
        $env:HEAVY_JOB_PRIORITY = $null
        $env:HEAVY_JOB_CPUS = $null
        $env:PROBE_OUT = Join-Path $TestDrive "probe-$([guid]::NewGuid()).txt"
        $script:repo = New-Fixture
        $script:out = Join-Path $TestDrive ([guid]::NewGuid())
        $script:priorityBefore = (Get-Process -Id $PID).PriorityClass
        $script:locationBefore = (Get-Location).Path
    }

    AfterEach {
        foreach ($kv in $script:savedEnv.GetEnumerator()) {
            Set-Item -Path "env:$($kv.Key)" -Value $kv.Value
        }
        (Get-Process -Id $PID).PriorityClass = $script:priorityBefore
        Set-Location -LiteralPath $script:locationBefore
    }

    It 'reports a failing check and leaves the calling shell at its priority and location' {
        & $runner -Repo $repo -Out $out *> $null

        $LASTEXITCODE | Should -Be 1
        (Get-Process -Id $PID).PriorityClass | Should -Be $priorityBefore
        (Get-Location).Path | Should -Be $locationBefore
        Get-Content -LiteralPath (Join-Path $out 'summary.txt') -Raw | Should -Match '(?m)^\s*[1-9]\d*\s+bad\.test\.sh\r?$'
    }

    It 'lists the checks in name order in summary.txt however they finish' {
        $slow = Join-Path $repo 'a-slow.test.sh'
        Set-Content -LiteralPath $slow -Value 'sleep 2'
        git -C $repo add -A

        & $runner -Repo $repo -Out $out -Parallel 2 *> $null

        $names = @(Get-Content -LiteralPath (Join-Path $out 'summary.txt') | ForEach-Object { ($_.Trim() -split '\s+', 2)[1] })
        $names.Count | Should -Be 4
        $names | Should -Be @($names | Sort-Object)
    }

    It 'reports a failing Pester file by its exit code' {
        Remove-Item -LiteralPath (Join-Path $repo 'bad.test.sh')
        Set-Content -LiteralPath (Join-Path $repo 'failing.Tests.ps1') -Value "Describe 'x' { It 'fails' { 1 | Should -Be 2 } }"
        git -C $repo add -A

        & $runner -Repo $repo -Out $out *> $null

        $LASTEXITCODE | Should -Be 1
        Get-Content -LiteralPath (Join-Path $out 'summary.txt') -Raw | Should -Match '(?m)^\s*[1-9]\d*\s+failing\.Tests\.ps1\r?$'
    }

    It 'stops before running anything when HEAVY_JOB_PRIORITY is not a value the platform takes' {
        $env:HEAVY_JOB_PRIORITY = 'High'

        { & $runner -Repo $repo -Out $out } | Should -Throw '*HEAVY_JOB_PRIORITY*'
        Test-Path -LiteralPath $out | Should -BeFalse
        (Get-Process -Id $PID).PriorityClass | Should -Be $priorityBefore
        (Get-Location).Path | Should -Be $locationBefore
    }

    It 'stops before running anything when HEAVY_JOB_CPUS is not a value the platform takes' {
        $env:HEAVY_JOB_CPUS = 'not-a-mask'

        { & $runner -Repo $repo -Out $out } | Should -Throw '*HEAVY_JOB_CPUS*'
        Test-Path -LiteralPath $out | Should -BeFalse
    }

    Context 'on Windows' -Skip:(-not $IsWindows) {
        It 'runs the checks at Idle on every core when neither variable is set' {
            & $runner -Repo $repo -Out $out *> $null

            $probe = Read-Probe $env:PROBE_OUT
            $probe.Priority | Should -Be 0x40          # IDLE_PRIORITY_CLASS
            $probe.Mask | Should -Be $probe.System
        }

        It 'runs the checks at BelowNormal on the cores HEAVY_JOB_CPUS masks' {
            $env:HEAVY_JOB_PRIORITY = 'BelowNormal'
            $env:HEAVY_JOB_CPUS = '1'

            & $runner -Repo $repo -Out $out *> $null

            $probe = Read-Probe $env:PROBE_OUT
            $probe.Priority | Should -Be 0x4000        # BELOW_NORMAL_PRIORITY_CLASS
            $probe.Mask | Should -Be 1
        }

        It 'stops before running anything when HEAVY_JOB_CPUS is <Mask>, a core this machine lacks' -Skip:([Environment]::ProcessorCount -ge 64) -TestCases @(
            @{ Mask = 'FFFFFFFFFFFFFFFF' }
            @{ Mask = '{0:X}' -f ([uint64]1 -shl [Environment]::ProcessorCount) }
        ) {
            $env:HEAVY_JOB_CPUS = $Mask

            { & $runner -Repo $repo -Out $out } | Should -Throw '*HEAVY_JOB_CPUS*'
            Test-Path -LiteralPath $out | Should -BeFalse
        }
    }
}

Describe 'Get-HeavyJobSetting' {
    BeforeAll {
        # Dot-sourced, the script defines its functions and runs nothing.
        . $runner
    }

    BeforeEach {
        $script:savedEnv = @{ HEAVY_JOB_PRIORITY = $env:HEAVY_JOB_PRIORITY; HEAVY_JOB_CPUS = $env:HEAVY_JOB_CPUS }
        $env:HEAVY_JOB_PRIORITY = $null
        $env:HEAVY_JOB_CPUS = $null
    }

    AfterEach {
        foreach ($kv in $script:savedEnv.GetEnumerator()) {
            Set-Item -Path "env:$($kv.Key)" -Value $kv.Value
        }
    }

    It 'names <Name> when its <Platform> value ends in a newline' -TestCases @(
        @{ Platform = 'Linux'; Name = 'HEAVY_JOB_PRIORITY'; Value = "19`n" }
        @{ Platform = 'Linux'; Name = 'HEAVY_JOB_CPUS'; Value = "8-15`n" }
        @{ Platform = 'Windows'; Name = 'HEAVY_JOB_PRIORITY'; Value = "Idle`n" }
    ) {
        Set-Item -Path "env:$Name" -Value $Value

        { Get-HeavyJobSetting -Platform $Platform } | Should -Throw "*$Name*"
    }

    It 'names HEAVY_JOB_PRIORITY when its <Platform> value is <Value>' -TestCases @(
        @{ Platform = 'Linux'; Value = '99999999999' }
        @{ Platform = 'Linux'; Value = ([string][char]0x0661 + [char]0x0669) }   # Arabic-Indic 19
    ) {
        $env:HEAVY_JOB_PRIORITY = $Value

        { Get-HeavyJobSetting -Platform $Platform } | Should -Throw '*HEAVY_JOB_PRIORITY*'
    }

    It 'names HEAVY_JOB_CPUS when its Linux list is written in digits taskset does not read' {
        $env:HEAVY_JOB_CPUS = [string][char]0x0668 + '-' + [char]0x0661 + [char]0x0665   # Arabic-Indic 8-15

        { Get-HeavyJobSetting -Platform Linux } | Should -Throw '*HEAVY_JOB_CPUS*'
    }

    It 'names HEAVY_JOB_CPUS when its Windows mask ends in a newline' -Skip:(-not $IsWindows) {
        $env:HEAVY_JOB_CPUS = "FF`n"

        { Get-HeavyJobSetting -Platform Windows } | Should -Throw '*HEAVY_JOB_CPUS*'
    }

    It 'defaults to nice 19 on Linux and macOS and to every core, as an integer' -TestCases @(
        @{ Platform = 'Linux' }
        @{ Platform = 'MacOS' }
    ) {
        $s = Get-HeavyJobSetting -Platform $Platform

        $s.Priority | Should -BeOfType [int]
        $s.Priority | Should -Be 19
        $s.Cpus | Should -BeNullOrEmpty
    }

    It 'defaults to Idle on every core on Windows' {
        $s = Get-HeavyJobSetting -Platform Windows

        $s.Priority | Should -BeExactly 'Idle'
        $s.Cpus | Should -BeNullOrEmpty
    }

    It 'takes only Idle or BelowNormal on Windows' -TestCases @(
        @{ Value = 'Normal' }
        @{ Value = 'High' }
    ) {
        $env:HEAVY_JOB_PRIORITY = $Value

        { Get-HeavyJobSetting -Platform Windows } | Should -Throw '*HEAVY_JOB_PRIORITY*'
    }

    It 'refuses a Windows mask of zero in any spelling' -TestCases @(
        @{ Value = '0' }
        @{ Value = '0000' }
        @{ Value = '0x0' }
    ) {
        $env:HEAVY_JOB_CPUS = $Value

        { Get-HeavyJobSetting -Platform Windows } | Should -Throw '*HEAVY_JOB_CPUS*'
    }

    It 'reads a Windows mask written with a 0x prefix' -Skip:(-not $IsWindows) {
        $env:HEAVY_JOB_CPUS = '0x1'

        (Get-HeavyJobSetting -Platform Windows).Cpus | Should -Be 1
    }

    It 'reads <Platform> values without a newline' -TestCases @(
        @{ Platform = 'Linux'; Priority = '10'; Cpus = '8-15,17'; Want = '10 8-15,17' }
        @{ Platform = 'MacOS'; Priority = '15'; Cpus = '8-15'; Want = '15 ' }
    ) {
        $env:HEAVY_JOB_PRIORITY = $Priority
        $env:HEAVY_JOB_CPUS = $Cpus

        $s = Get-HeavyJobSetting -Platform $Platform
        "$($s.Priority) $($s.Cpus)" | Should -Be $Want
    }
}
