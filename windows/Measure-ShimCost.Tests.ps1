BeforeAll {
    . $PSScriptRoot/Measure-ShimCost.ps1
    $script:syncScript = Join-Path $PSScriptRoot 'Sync-MiseBinFarm.ps1'
}

Describe 'Get-ShimExclusion' {
    It 'Sync-MiseBinFarm.ps1 が除外する名前を、そのスクリプトから読む' {
        $names = Get-ShimExclusion -SyncScript $syncScript

        $names | Should -Contain 'python*'
        $names | Should -Contain 'rustup'
    }

    It '除外の一覧が見つからなければ黙って空にせず止まる' {
        $empty = Join-Path $TestDrive 'Sync-Without-Exclude.ps1'
        Set-Content -LiteralPath $empty -Value 'Write-Host "no list here"'

        { Get-ShimExclusion -SyncScript $empty } | Should -Throw '*$exclude*'
    }
}

Describe 'Get-ShimClassification' {
    BeforeAll {
        $root = Join-Path $TestDrive 'classification'
        $shims = New-Item -ItemType Directory (Join-Path $root 'shims')
        $binA = New-Item -ItemType Directory (Join-Path $root 'binA')
        $binB = New-Item -ItemType Directory (Join-Path $root 'binB')
        foreach ($name in 'a', 'b', 'c', 'd', 'e', 'f', 'python') {
            New-Item -ItemType File (Join-Path $shims "$name.exe") | Out-Null
        }
        New-Item -ItemType File (Join-Path $shims 'not-a-shim.txt') | Out-Null
        New-Item -ItemType File (Join-Path $binA 'a.exe') | Out-Null           # a: a plain exe
        New-Item -ItemType File (Join-Path $binB 'b.exe') | Out-Null           # b: an exe with a DLL beside it
        New-Item -ItemType File (Join-Path $binB 'helper.dll') | Out-Null
        New-Item -ItemType File (Join-Path $binA 'd') | Out-Null               # d: a script with a .cmd beside it
        New-Item -ItemType File (Join-Path $binA 'd.cmd') | Out-Null
        New-Item -ItemType File (Join-Path $binA 'e') | Out-Null               # e: a script cmd.exe cannot run
        New-Item -ItemType File (Join-Path $binA 'f.cmd') | Out-Null           # f: a batch file
        $result = Get-ShimClassification -ShimsDir $shims.FullName -BinPath $binA.FullName, $binB.FullName -Exclude 'python*'
    }

    It 'shim の .exe だけを数える' {
        $result.Total | Should -Be 7
    }

    It '行き先ごとに分ける' {
        $result.Count.Link | Should -Be 1
        $result.Count.Wrapper | Should -Be 2
        $result.Count.DllBeside | Should -Be 1
        $result.Count.NothingRunnable | Should -Be 1
        $result.Count.NoTarget | Should -Be 1
        $result.Count.ExcludedByName | Should -Be 1
    }

    It '分けた数の合計は shim の数に一致する' {
        ($result.Count.Values | Measure-Object -Sum).Sum | Should -Be $result.Total
    }

    It '各 shim の名前と行き先を返す' {
        ($result.Items | Where-Object Name -EQ 'b').Reason | Should -Be 'DllBeside'
        ($result.Items | Where-Object Name -EQ 'python').Reason | Should -Be 'ExcludedByName'
    }

    It '何も書き換えない' {
        $before = Get-ChildItem -LiteralPath $root -Recurse | ForEach-Object { "$($_.FullName)|$($_.LastWriteTimeUtc.Ticks)|$($_.Length)" }

        Get-ShimClassification -ShimsDir $shims.FullName -BinPath $binA.FullName, $binB.FullName -Exclude 'python*' | Out-Null

        $after = Get-ChildItem -LiteralPath $root -Recurse | ForEach-Object { "$($_.FullName)|$($_.LastWriteTimeUtc.Ticks)|$($_.Length)" }
        $after | Should -Be $before
    }
}

Describe 'Get-LaunchSummary' {
    It '奇数個なら真ん中の値を中央値にする' {
        (Get-LaunchSummary 30, 10, 20).Median | Should -Be 20
    }

    It '偶数個なら真ん中の 2 つの平均を中央値にする' {
        (Get-LaunchSummary 4, 1, 3, 2).Median | Should -Be 2.5
    }

    It '最小・最大・回数を返す' {
        $s = Get-LaunchSummary 30, 10, 20

        $s.Min | Should -Be 10
        $s.Max | Should -Be 30
        $s.Count | Should -Be 3
    }
}

Describe 'Measure-Launch' {
    It '数に入れない 1 回の試し実行のあと、指定した回数だけ計る' {
        $script:calls = 0

        $summary = Measure-Launch -Command { $script:calls++ } -Runs 3

        $script:calls | Should -Be 4
        $summary.Count | Should -Be 3
    }
}

Describe 'ConvertTo-MiseVersion' {
    It 'mise --version の出力から版だけを取り出す' {
        ConvertTo-MiseVersion '2026.7.13 windows-x64 (2026-07-24)' | Should -Be '2026.7.13'
    }
}

Describe 'Measure-ShimCost.ps1 は読み取り専用' {
    It '書き込み・削除・移動のコマンドを呼ばない' {
        $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot 'Measure-ShimCost.ps1'), [ref]$null, [ref]$null)
        $called = $ast.FindAll({ $args[0] -is [System.Management.Automation.Language.CommandAst] }, $true) |
            ForEach-Object { $_.GetCommandName() } | Where-Object { $_ } | Sort-Object -Unique
        $writers = 'Set-Content', 'Add-Content', 'Out-File', 'New-Item', 'Remove-Item', 'Move-Item', 'Copy-Item',
            'Rename-Item', 'Set-ItemProperty', 'New-ItemProperty', 'Clear-Content', 'Set-Location'

        $called | Where-Object { $_ -in $writers } | Should -BeNullOrEmpty
    }
}

Describe 'Format-ShimCostReport' {
    BeforeAll {
        $context = [pscustomobject]@{ Date = '2026-12-27'; Mise = '2026.7.13'; Pwsh = '7.6.11'; WindowsBuild = 26300 }
        $classification = [pscustomobject]@{
            Total = 10
            Count = [ordered]@{ Link = 6; Wrapper = 1; ExcludedByName = 1; NoTarget = 1; DllBeside = 1; NothingRunnable = 0 }
            Items = @()
        }
        $timing = [ordered]@{
            'cmd /c exit' = [pscustomobject]@{ Median = 40.0; Min = 36.0; Max = 70.0; Count = 15 }
            'shim'        = [pscustomobject]@{ Median = 250.0; Min = 200.0; Max = 330.0; Count = 15 }
            'farm link'   = [pscustomobject]@{ Median = 15.0; Min = 14.0; Max = 20.0; Count = 15 }
        }
        $report = (Format-ShimCostReport -Context $context -Classification $classification -Timing $timing -Tool 'bat') -join "`n"
    }

    It '日付と mise・pwsh・Windows の版を先頭に書く' {
        $report | Should -Match '2026-12-27'
        $report | Should -Match 'mise 2026\.7\.13'
        $report | Should -Match 'pwsh 7\.6\.11'
        $report | Should -Match 'build 26300'
    }

    It '行き先ごとの数と、計測の回数・中央値・最小・最大を書く' {
        $report | Should -Match 'DllBeside\s+1'
        $report | Should -Match '15 runs'
        $report | Should -Match 'median\s+250'
    }

    It '利用者のプロファイルのパスを含めない' {
        $report | Should -Not -Match ([regex]::Escape($env:USERPROFILE))
        $report | Should -Not -Match ([regex]::Escape($env:LOCALAPPDATA))
    }
}
