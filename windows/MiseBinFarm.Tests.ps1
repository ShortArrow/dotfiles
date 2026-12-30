BeforeAll {
    . $PSScriptRoot/MiseBinFarm.ps1

    function New-TestDir {
        $dir = Join-Path (Convert-Path $TestDrive) ([guid]::NewGuid())
        New-Item -ItemType Directory -Path $dir | Out-Null
        $dir
    }
    function Set-FakeMise {
        # mise.cmd first on PATH: prints the folder it was run in, or nothing / fails.
        # Returns the folder mise.cmd is in, which the Stderr, Fail and Mixed behaviours print as their one existing bin path.
        param([ValidateSet('Cwd', 'Empty', 'Fail', 'Stderr', 'Missing', 'Mixed')][string]$Behaviour)
        $dir = New-TestDir
        $body = switch ($Behaviour) {
            'Cwd' { '@echo %CD%' }
            'Empty' { '@rem prints nothing' }
            'Stderr' { "@cd /d %~dp0`n@echo %CD%`n@echo a warning 1>&2" }
            'Fail' { "@cd /d %~dp0`n@echo %CD%`n@exit /b 3" }
            'Missing' { '@echo C:\no\such\bin\dir' }
            'Mixed' { "@cd /d %~dp0`n@echo %CD%`n@echo C:\no\such\bin\dir" }
        }
        Set-Content -LiteralPath (Join-Path $dir 'mise.cmd') -Value $body -Encoding ascii
        $env:PATH = "$dir;$script:SavedPath"
        $dir
    }
    function New-TestLink {
        param([string]$Path, [string]$Target)
        if (-not (Test-Path -LiteralPath $Target)) { New-Item -ItemType File -Path $Target -Force | Out-Null }
        New-Item -ItemType SymbolicLink -Path $Path -Target $Target | Out-Null
    }
    function Get-FarmState {
        # The farm as comparable text: one "name|kind|target" line per entry.
        param([string]$Farm)
        @(Get-ChildItem -LiteralPath $Farm -File -Force | Sort-Object Name | ForEach-Object {
                $kind = if ($_.LinkType) { 'Link' } else { 'File' }
                "$($_.Name)|$kind|$(Get-FarmEntryTarget $_)"
            })
    }
    $script:SavedPath = $env:PATH
}

Describe 'Resolve-FarmEntry' {
    BeforeEach {
        $bin = Join-Path $TestDrive ([guid]::NewGuid())
        New-Item -ItemType Directory -Path $bin | Out-Null
    }

    It '実体が exe ならシムと同名のリンクにする' {
        $exe = Join-Path $bin 'rg.exe'; New-Item -ItemType File -Path $exe | Out-Null
        $entry = Resolve-FarmEntry -Name 'rg' -Target $exe
        $entry.File | Should -Be 'rg.exe'
        $entry.Kind | Should -Be 'Link'
        $entry.Target | Should -Be $exe
    }

    It '隣に DLL がある exe は置かない（リンク越しだと DLL をファームで探して起動できない）' {
        $exe = Join-Path $bin 'java.exe'
        New-Item -ItemType File -Path $exe, (Join-Path $bin 'jli.dll') | Out-Null
        Resolve-FarmEntry -Name 'java' -Target $exe | Should -BeNullOrEmpty
    }

    It '隣に DLL があっても .cmd はラッパーにする（実体をその場所から起動する）' {
        $cmd = Join-Path $bin 'tool.cmd'
        New-Item -ItemType File -Path $cmd, (Join-Path $bin 'helper.dll') | Out-Null
        (Resolve-FarmEntry -Name 'tool' -Target $cmd).Kind | Should -Be 'Wrapper'
    }

    It '/ 混じりの実体パスは OS がリンク先に記録する形に正規化する' {
        New-Item -ItemType Directory -Path (Join-Path $bin 'sub') | Out-Null
        $exe = Join-Path $bin 'sub\cmake.exe'; New-Item -ItemType File -Path $exe | Out-Null
        (Resolve-FarmEntry -Name 'cmake' -Target "$bin/sub\cmake.exe").Target | Should -Be $exe
    }

    It '拡張子なしの npm スクリプトは隣の .cmd を呼ぶラッパーにする' {
        $script = Join-Path $bin 'gemini'
        New-Item -ItemType File -Path $script, "$script.cmd", "$script.ps1" | Out-Null
        $entry = Resolve-FarmEntry -Name 'gemini' -Target $script
        $entry.File | Should -Be 'gemini.cmd'
        $entry.Kind | Should -Be 'Wrapper'
        $entry.Target | Should -Be "$script.cmd"
    }

    It '.cmd が無く .bat だけあればそれを呼ぶ' {
        $script = Join-Path $bin 'gradle'
        New-Item -ItemType File -Path $script, "$script.bat" | Out-Null
        (Resolve-FarmEntry -Name 'gradle' -Target $script).Target | Should -Be "$script.bat"
    }

    It '実体そのものが .cmd ならそれを呼ぶ' {
        $cmd = Join-Path $bin 'tool.cmd'; New-Item -ItemType File -Path $cmd | Out-Null
        $entry = Resolve-FarmEntry -Name 'tool' -Target $cmd
        $entry.Kind | Should -Be 'Wrapper'
        $entry.Target | Should -Be $cmd
    }

    It '実体そのものが .bat ならそれを呼ぶ' {
        $bat = Join-Path $bin 'tool.bat'; New-Item -ItemType File -Path $bat | Out-Null
        $entry = Resolve-FarmEntry -Name 'tool' -Target $bat
        $entry.File | Should -Be 'tool.cmd'
        $entry.Kind | Should -Be 'Wrapper'
        $entry.Target | Should -Be $bat
    }

    It '拡張子なしの実体の隣に .cmd と .bat の両方があれば .cmd を呼ぶ' {
        $script = Join-Path $bin 'both'
        New-Item -ItemType File -Path $script, "$script.cmd", "$script.bat" | Out-Null
        (Resolve-FarmEntry -Name 'both' -Target $script).Target | Should -Be "$script.cmd"
    }

    It 'cmd から起動できる実体が無ければ $null' {
        $script = Join-Path $bin 'shonly'; New-Item -ItemType File -Path $script | Out-Null
        Resolve-FarmEntry -Name 'shonly' -Target $script | Should -BeNullOrEmpty
    }
}

Describe 'Find-FarmTarget' {
    BeforeEach {
        $first = Join-Path $TestDrive ([guid]::NewGuid())
        $second = Join-Path $TestDrive ([guid]::NewGuid())
        New-Item -ItemType Directory -Path $first, $second | Out-Null
    }

    It '先に並ぶ bin パスにある実体を返す' {
        New-Item -ItemType File -Path (Join-Path $first 'runex.exe'), (Join-Path $second 'runex.exe') | Out-Null
        Find-FarmTarget -Name 'runex' -BinPath $first, $second | Should -Be (Join-Path $first 'runex.exe')
    }

    It '前の bin パスに無ければ後ろから探す' {
        New-Item -ItemType File -Path (Join-Path $second 'runex.exe') | Out-Null
        Find-FarmTarget -Name 'runex' -BinPath $first, $second | Should -Be (Join-Path $second 'runex.exe')
    }

    It '拡張子なしの npm スクリプトも実体として返す' {
        New-Item -ItemType File -Path (Join-Path $first 'gemini'), (Join-Path $first 'gemini.cmd') | Out-Null
        Find-FarmTarget -Name 'gemini' -BinPath $first | Should -Be (Join-Path $first 'gemini')
    }

    It '同じ bin パスでは .exe、拡張子なし、.cmd、.bat の順に選ぶ' {
        $files = 'x.exe', 'x', 'x.cmd', 'x.bat' | ForEach-Object { Join-Path $first $_ }
        New-Item -ItemType File -Path $files | Out-Null
        foreach ($expected in $files) {
            Find-FarmTarget -Name 'x' -BinPath $first | Should -Be $expected
            Remove-Item -LiteralPath $expected
        }
    }

    It 'どの bin パスにも無ければ $null' {
        Find-FarmTarget -Name 'none' -BinPath $first, (Join-Path $TestDrive 'missing') | Should -BeNullOrEmpty
    }
}

Describe 'New-FarmWrapperText と Get-FarmEntryTarget' {
    It 'ラッパーは実体を引数ごと呼ぶ 1 行で、その実体を読み戻せる' {
        $target = 'C:\mise\installs\npm-x\1.0.0\node_modules\.bin\x.cmd'
        $text = New-FarmWrapperText -Target $target
        $text | Should -Be "@`"$target`" %*"
        $file = Join-Path $TestDrive 'x.cmd'
        Set-Content -LiteralPath $file -Value $text
        Get-FarmEntryTarget (Get-Item -LiteralPath $file) | Should -Be $target
    }

    It 'ラッパーの形をしていないファイルは $null' {
        $file = Join-Path $TestDrive 'other.cmd'
        Set-Content -LiteralPath $file -Value '@echo hi'
        Get-FarmEntryTarget (Get-Item -LiteralPath $file) | Should -BeNullOrEmpty
    }

    It '実体を引数ごと渡さない行はラッパーとみなさない' {
        $file = Join-Path $TestDrive 'partial.cmd'
        Set-Content -LiteralPath $file -Value '@"C:\mise\x.exe" --fixed'
        Get-FarmEntryTarget (Get-Item -LiteralPath $file) | Should -BeNullOrEmpty
    }

    It '先頭の 1 行だけでラッパーかどうかを決める' {
        $file = Join-Path $TestDrive 'twolines.cmd'
        Set-Content -LiteralPath $file -Value '@"C:\mise\x.exe" %*', 'echo more'
        Get-FarmEntryTarget (Get-Item -LiteralPath $file) | Should -Be 'C:\mise\x.exe'
    }

    It 'シンボリックリンクはリンク先を返す' {
        $real = Join-Path $TestDrive 'real.exe'
        New-Item -ItemType File -Path $real | Out-Null
        $link = Join-Path $TestDrive 'farm-link.exe'
        New-Item -ItemType SymbolicLink -Path $link -Target $real | Out-Null
        Get-FarmEntryTarget (Get-Item -LiteralPath $link -Force) | Should -Be $real
    }
}

AfterAll { $env:PATH = $script:SavedPath }

Describe 'Get-GlobalBinPath' {
    AfterEach { $env:PATH = $script:SavedPath }

    It '呼び出し元のフォルダに関わらず、指定したグローバル側のフォルダで mise を実行する' {
        Set-FakeMise Cwd | Out-Null
        $global = New-TestDir; $project = New-TestDir
        Push-Location $project
        try { $paths = Get-GlobalBinPath -GlobalDir $global } finally { Pop-Location }
        $paths | Should -Be $global
        $paths | Should -Not -Contain $project
    }

    It '実行が済んだら呼び出し元のフォルダに戻る' {
        Set-FakeMise Cwd | Out-Null
        $global = New-TestDir; $project = New-TestDir
        Push-Location $project
        try {
            Get-GlobalBinPath -GlobalDir $global | Out-Null
            (Get-Location).ProviderPath | Should -Be $project
        } finally { Pop-Location }
    }

    It 'mise が bin パスを 1 つも返さなければ throw する' {
        Set-FakeMise Empty | Out-Null
        { Get-GlobalBinPath -GlobalDir (New-TestDir) } | Should -Throw '*bin-paths*'
    }

    It 'mise が stderr に書くだけで正常終了なら、bin パスを返す' {
        $bin = Set-FakeMise Stderr
        Get-GlobalBinPath -GlobalDir (New-TestDir) | Should -Be $bin
    }

    It '直前の native コマンドが失敗していても、その終了コードを引き継がない' {
        $bin = Set-FakeMise Stderr
        cmd /c exit 5
        $LASTEXITCODE | Should -Be 5
        Get-GlobalBinPath -GlobalDir (New-TestDir) | Should -Be $bin
    }

    It 'mise が異常終了したら、終了コードを示して throw する' {
        Set-FakeMise Fail | Out-Null
        { Get-GlobalBinPath -GlobalDir (New-TestDir) } | Should -Throw '*exit code 3*'
    }

    It '返ってきた bin パスが 1 つでも無ければ、その場所を示して throw する' {
        Set-FakeMise Mixed | Out-Null
        { Get-GlobalBinPath -GlobalDir (New-TestDir) } | Should -Throw '*C:\no\such\bin\dir*'
    }

    It 'bin パスが全部無くても throw する' {
        Set-FakeMise Missing | Out-Null
        { Get-GlobalBinPath -GlobalDir (New-TestDir) } | Should -Throw '*C:\no\such\bin\dir*'
    }
}

Describe 'Get-FarmWanted' {
    BeforeEach {
        $shims = New-TestDir; $plain = New-TestDir; $jdk = New-TestDir
        $bin = $plain, $jdk
        foreach ($name in 'rg', 'java', 'python', 'orphan') { New-Item -ItemType File -Path (Join-Path $shims "$name.exe") | Out-Null }
        New-Item -ItemType File -Path (Join-Path $plain 'rg.exe'), (Join-Path $plain 'python.exe'), (Join-Path $jdk 'java.exe'), (Join-Path $jdk 'java.dll') | Out-Null
    }

    It '実体のあるツールだけを、シムと同じ名前の項目にする' {
        $wanted = Get-FarmWanted -ShimsDir $shims -BinPath $bin -Exclude @()
        $wanted.Keys | Should -Contain 'rg.exe'
        $wanted['rg.exe'].Target | Should -Be (Join-Path $plain 'rg.exe')
        $wanted.Keys | Should -Not -Contain 'orphan.exe'
    }

    It '隣に DLL がある exe は項目にしない' {
        $keys = (Get-FarmWanted -ShimsDir $shims -BinPath $bin -Exclude @()).Keys
        $keys | Should -Contain 'rg.exe'
        $keys | Should -Not -Contain 'java.exe'
    }

    It '除外パターンに当たる名前は項目にしない' {
        $keys = (Get-FarmWanted -ShimsDir $shims -BinPath $bin -Exclude @('python*')).Keys
        $keys | Should -Contain 'rg.exe'
        $keys | Should -Not -Contain 'python.exe'
    }
}

Describe 'Get-FarmChanges と Invoke-FarmChanges' {
    BeforeEach {
        $root = New-TestDir
        $farm = Join-Path $root 'bin'; New-Item -ItemType Directory -Path $farm | Out-Null
        $old = Join-Path $root 'old'; $new = Join-Path $root 'new'
        New-Item -ItemType Directory -Path $old, $new | Out-Null
        New-Item -ItemType File -Path (Join-Path $new 'keep.exe'), (Join-Path $new 'moved.exe'), (Join-Path $new 'fresh.exe') | Out-Null
        New-TestLink (Join-Path $farm 'keep.exe') (Join-Path $new 'keep.exe')
        New-TestLink (Join-Path $farm 'moved.exe') (Join-Path $old 'moved.exe')
        New-TestLink (Join-Path $farm 'stale.exe') (Join-Path $old 'stale.exe')
        $wanted = @{}
        foreach ($name in 'keep', 'moved', 'fresh') {
            $wanted["$name.exe"] = [pscustomobject]@{ File = "$name.exe"; Kind = 'Link'; Target = Join-Path $new "$name.exe" }
        }
        $wanted['run.cmd'] = [pscustomobject]@{ File = 'run.cmd'; Kind = 'Wrapper'; Target = Join-Path $new 'run.bat' }
    }

    It '無い項目は Create、実体が変わった項目は Update、要らない項目は Prune に分ける' {
        $changes = Get-FarmChanges -Farm $farm -Wanted $wanted
        @($changes.Create.File) | Should -Be @('fresh.exe', 'run.cmd')
        @($changes.Update.File) | Should -Be @('moved.exe')
        @($changes.Prune.Name) | Should -Be @('stale.exe')
        $changes.Any | Should -BeTrue
    }

    It '変わるものが無ければ Any は偽' {
        $same = @{ 'keep.exe' = $wanted['keep.exe'] }
        Remove-Item (Join-Path $farm 'moved.exe'), (Join-Path $farm 'stale.exe')
        (Get-FarmChanges -Farm $farm -Wanted $same).Any | Should -BeFalse
    }

    It 'farm がまだ無ければ全項目が Create' {
        $changes = Get-FarmChanges -Farm (Join-Path $root 'absent') -Wanted $wanted
        $changes.Create.Count | Should -Be 4
        $changes.Prune.Count | Should -Be 0
    }

    It '計画が farm の項目を全部消して何も残さないなら、throw する' {
        $changes = Get-FarmChanges -Farm $farm -Wanted @{}
        $changes.Prune.Count | Should -Be 3
        { Assert-FarmPlan -Farm $farm -Changes $changes } | Should -Throw '*every*'
    }

    It '全部消す計画は、-AllowLargePrune があっても throw する' {
        $changes = Get-FarmChanges -Farm $farm -Wanted @{}
        { Assert-FarmPlan -Farm $farm -Changes $changes -AllowLargePrune } | Should -Throw '*every*'
    }

    It '消すのが一部で、半分以下なら throw しない' {
        { Assert-FarmPlan -Farm $farm -Changes (Get-FarmChanges -Farm $farm -Wanted $wanted) } | Should -Not -Throw
    }

    It '消すのがちょうど半分なら throw しない(半分を超えたときだけ止める)' {
        New-TestLink (Join-Path $farm 'stale2.exe') (Join-Path $old 'stale2.exe')
        $half = @{ 'keep.exe' = $wanted['keep.exe']; 'moved.exe' = $wanted['moved.exe'] }
        $changes = Get-FarmChanges -Farm $farm -Wanted $half
        $changes.Prune.Count | Should -Be 2
        { Assert-FarmPlan -Farm $farm -Changes $changes } | Should -Not -Throw
    }

    It '半分を超えて消す計画は、消す数と全体の数を示して throw し、-AllowLargePrune で通る' {
        $mostly = @{ 'keep.exe' = $wanted['keep.exe'] }
        $changes = Get-FarmChanges -Farm $farm -Wanted $mostly
        $changes.Prune.Count | Should -Be 2
        { Assert-FarmPlan -Farm $farm -Changes $changes } | Should -Throw '*prune 2 of 3*-AllowLargePrune*'
        { Assert-FarmPlan -Farm $farm -Changes $changes -AllowLargePrune } | Should -Not -Throw
    }

    It '新しい項目で全部を置き換える計画は、消す割合が大きいので -AllowLargePrune が要る' {
        $replaced = @{ 'fresh.exe' = $wanted['fresh.exe'] }
        $changes = Get-FarmChanges -Farm $farm -Wanted $replaced
        { Assert-FarmPlan -Farm $farm -Changes $changes } | Should -Throw '*-AllowLargePrune*'
        { Assert-FarmPlan -Farm $farm -Changes $changes -AllowLargePrune } | Should -Not -Throw
    }

    It 'farm がまだ無いときは、消す割合を見ない' {
        $changes = Get-FarmChanges -Farm (Join-Path $root 'absent') -Wanted $wanted
        { Assert-FarmPlan -Farm (Join-Path $root 'absent') -Changes $changes } | Should -Not -Throw
    }

    It '空の farm に何も無い計画は、消すものが無いので throw しない' {
        $empty = Join-Path $root 'empty'; New-Item -ItemType Directory -Path $empty | Out-Null
        { Assert-FarmPlan -Farm $empty -Changes (Get-FarmChanges -Farm $empty -Wanted @{}) } | Should -Not -Throw
    }

    It '適用すると farm が wanted と同じになり、件数を返す' {
        $changes = Get-FarmChanges -Farm $farm -Wanted $wanted
        $result = Invoke-FarmChanges -Farm $farm -Changes $changes
        ($result.Created, $result.Updated, $result.Pruned) -join ',' | Should -Be '2,1,1'
        Get-FarmState $farm | Should -Be @(
            "fresh.exe|Link|$(Join-Path $new 'fresh.exe')",
            "keep.exe|Link|$(Join-Path $new 'keep.exe')",
            "moved.exe|Link|$(Join-Path $new 'moved.exe')",
            "run.cmd|File|$(Join-Path $new 'run.bat')")
        Get-Content -LiteralPath (Join-Path $farm 'run.cmd') -TotalCount 1 | Should -Be (New-FarmWrapperText -Target (Join-Path $new 'run.bat'))
    }
}

Describe 'Backup-Farm と Restore-FarmBackup' {
    BeforeEach {
        $root = New-TestDir
        $farm = Join-Path $root 'bin'; New-Item -ItemType Directory -Path $farm | Out-Null
        $tools = Join-Path $root 'tools'; New-Item -ItemType Directory -Path $tools | Out-Null
        New-TestLink (Join-Path $farm 'rg.exe') (Join-Path $tools 'rg.exe')
        New-TestLink (Join-Path $farm 'java.exe') (Join-Path $tools 'java.exe')
        Set-Content -LiteralPath (Join-Path $farm 'npm.cmd') -Value (New-FarmWrapperText -Target (Join-Path $tools 'npm.cmd')) -Encoding ascii
        $original = Get-FarmState $farm
    }

    It '退避は全項目を、同じ種類・同じ実体のまま別フォルダに複製し、元の farm は変えない' {
        $backup = Backup-Farm -Farm $farm
        $backup | Should -BeLike "$farm.bak-*"
        Get-FarmState $backup | Should -Be $original
        Get-FarmState $farm | Should -Be $original
    }

    It '退避先は PATH に載る farm の外に作る' {
        $backup = Backup-Farm -Farm $farm
        (Split-Path $backup -Parent) | Should -Be $root
        $backup | Should -Not -BeLike "$farm\*"
    }

    It '空の farm と無い farm は退避するものが無いので $null' {
        Backup-Farm -Farm (Join-Path $root 'absent') | Should -BeNullOrEmpty
        $empty = Join-Path $root 'empty'; New-Item -ItemType Directory -Path $empty | Out-Null
        Backup-Farm -Farm $empty | Should -BeNullOrEmpty
        Get-ChildItem -LiteralPath $root -Directory -Filter '*.bak-*' | Should -BeNullOrEmpty
    }

    It '壊れたリンクと読み取り専用のファイルも、退避して復元できる' {
        New-Item -ItemType SymbolicLink -Path (Join-Path $farm 'dangling.exe') -Target (Join-Path $tools 'missing.exe') | Out-Null
        Set-ItemProperty -LiteralPath (Join-Path $farm 'npm.cmd') -Name IsReadOnly -Value $true
        $state = Get-FarmState $farm
        $backup = Backup-Farm -Farm $farm
        Get-FarmState $backup | Should -Be $state
        Get-ChildItem -LiteralPath $farm -File | ForEach-Object { Set-ItemProperty -LiteralPath $_.FullName -Name IsReadOnly -Value $false }
        Remove-Item (Join-Path $farm 'rg.exe'), (Join-Path $farm 'dangling.exe')
        Restore-FarmBackup -Farm $farm -Backup $backup | Out-Null
        Get-FarmState $farm | Should -Be $state
    }

    It '退避は新しい順に 3 つだけ残し、古いものから消す' {
        $made = 1..5 | ForEach-Object { Start-Sleep -Milliseconds 20; Backup-Farm -Farm $farm }
        $left = @(Get-ChildItem -LiteralPath $root -Directory -Filter 'bin.bak-*' | Sort-Object Name | ForEach-Object FullName)
        $left | Should -Be @($made[2], $made[3], $made[4])
    }

    It '退避の名前の形をしていないフォルダは消さない' {
        $other = Join-Path $root 'bin.bak-0-mine'; New-Item -ItemType Directory -Path $other | Out-Null
        1..5 | ForEach-Object { Start-Sleep -Milliseconds 20; Backup-Farm -Farm $farm | Out-Null }
        Test-Path -LiteralPath $other | Should -BeTrue
    }

    It '名前の日時が今より後の退避が 3 つあっても、今回作った退避は消さずに返す' {
        foreach ($stamp in '29990101-000000-001', '29990101-000000-002', '29990101-000000-003') {
            $later = Join-Path $root "bin.bak-$stamp"; New-Item -ItemType Directory -Path $later | Out-Null
            New-Item -ItemType File -Path (Join-Path $later 'x.exe') | Out-Null
        }
        $backup = Backup-Farm -Farm $farm
        Test-Path -LiteralPath $backup -PathType Container | Should -BeTrue
        Get-FarmState $backup | Should -Be $original
        @(Get-FarmBackup -Farm $farm).Count | Should -Be 3
    }

    It '退避が作られていなければ throw する(書き込みへ進ませない)' {
        Mock Move-Item { }
        { Backup-Farm -Farm $farm } | Should -Throw '*backup*'
    }

    It '退避の途中で失敗したら throw し、復元の候補になる半端なフォルダを残さない' {
        $good = Backup-Farm -Farm $farm
        Start-Sleep -Milliseconds 20
        $script:copies = 0
        Mock Copy-FarmEntry { $script:copies++; if ($script:copies -ge 2) { throw 'disk full' } }
        { Backup-Farm -Farm $farm } | Should -Throw '*disk full*'
        @(Get-FarmBackup -Farm $farm) | Should -Be @($good)
        @(Get-ChildItem -LiteralPath $root -Directory -Filter 'bin.bak-*').Count | Should -Be 1
    }

    It '退避の途中の置き場は、完成するまで退避の名前の形にしない' {
        $script:seen = $null
        Mock Copy-FarmEntry { $script:seen = @(Get-FarmBackup -Farm $farm).Count }
        Backup-Farm -Farm $farm | Out-Null
        $script:seen | Should -Be 0
    }

    It '復元に指定する退避は、この farm の退避の名前の形でなければ throw し、farm を変えない' {
        $foreign = Join-Path $root 'somewhere'; New-Item -ItemType Directory -Path $foreign | Out-Null
        New-Item -ItemType File -Path (Join-Path $foreign 'evil.exe') | Out-Null
        $otherFarm = Join-Path $root 'other.bak-20200101-000000-000'; New-Item -ItemType Directory -Path $otherFarm | Out-Null
        New-Item -ItemType File -Path (Join-Path $otherFarm 'evil.exe') | Out-Null
        foreach ($bad in $foreign, $otherFarm, $tools) {
            { Restore-FarmBackup -Farm $farm -Backup $bad } | Should -Throw '*backup*'
        }
        Get-FarmState $farm | Should -Be $original
    }

    It '復元に指定する退避が空なら throw し、farm を変えない' {
        $empty = Join-Path $root 'bin.bak-20200101-000000-000'; New-Item -ItemType Directory -Path $empty | Out-Null
        { Restore-FarmBackup -Farm $farm -Backup $empty } | Should -Throw '*empty*'
        Get-FarmState $farm | Should -Be $original
        @(Get-FarmBackup -Farm $farm).Count | Should -Be 1
    }

    It '指定なしで一番新しい退避が空なら throw し、farm を変えない' {
        Backup-Farm -Farm $farm | Out-Null
        New-Item -ItemType Directory -Path (Join-Path $root 'bin.bak-29990101-000000-000') | Out-Null
        { Restore-FarmBackup -Farm $farm } | Should -Throw '*empty*'
        Get-FarmState $farm | Should -Be $original
    }

    It '復元の途中で書き込みに失敗したら、farm を復元前の状態に戻し、復元前の退避の場所をエラーに書く' {
        $backup = Backup-Farm -Farm $farm
        Remove-Item (Join-Path $farm 'java.exe')
        New-TestLink (Join-Path $farm 'extra.exe') (Join-Path $tools 'extra.exe')
        $beforeRestore = Get-FarmState $farm
        Start-Sleep -Milliseconds 20
        $script:RealCopy = (Get-Command Copy-FarmEntry).ScriptBlock
        $script:bk = $backup; $script:n = 0
        Mock Copy-FarmEntry { & $script:RealCopy -Item $Item -Destination $Destination }
        Mock Copy-FarmEntry {
            $script:n++
            if ($script:n -ge 2) { throw 'disk full' }
            & $script:RealCopy -Item $Item -Destination $Destination
        } -ParameterFilter { $Item.FullName -like "$script:bk*" }
        $thrown = $null
        try { Restore-FarmBackup -Farm $farm -Backup $backup | Out-Null } catch { $thrown = $_.Exception.Message }
        $thrown | Should -BeLike '*disk full*'
        $previous = @(Get-FarmBackup -Farm $farm)[0]
        $previous | Should -Not -Be $backup
        $thrown | Should -BeLike "*$previous*"
        Get-FarmState $farm | Should -Be $beforeRestore
        Get-FarmState $previous | Should -Be $beforeRestore
    }

    It '相対パスで渡した退避も、今のフォルダを基準に解決して復元する' {
        $backup = Backup-Farm -Farm $farm
        Remove-Item (Join-Path $farm 'java.exe')
        Push-Location $root
        try { Restore-FarmBackup -Farm $farm -Backup (Split-Path $backup -Leaf) | Out-Null } finally { Pop-Location }
        Get-FarmState $farm | Should -Be $original
    }

    It '相対パスの退避が退避でなければ、解決した場所をエラーに書く' {
        Push-Location $root
        try { { Restore-FarmBackup -Farm $farm -Backup 'tools' } | Should -Throw "*$tools*" } finally { Pop-Location }
    }

    It '末尾に区切りがあっても、この farm の退避なら復元できる' {
        $backup = Backup-Farm -Farm $farm
        Remove-Item (Join-Path $farm 'java.exe')
        Restore-FarmBackup -Farm $farm -Backup "$backup\" | Out-Null
        Get-FarmState $farm | Should -Be $original
    }

    It '復元は farm を退避した時点の全項目に戻す(消した項目、足した項目、付け替えた項目)' {
        $backup = Backup-Farm -Farm $farm
        Remove-Item (Join-Path $farm 'java.exe'), (Join-Path $farm 'npm.cmd')
        New-TestLink (Join-Path $farm 'extra.exe') (Join-Path $tools 'extra.exe')
        Remove-Item (Join-Path $farm 'rg.exe'); New-TestLink (Join-Path $farm 'rg.exe') (Join-Path $tools 'other.exe')
        Restore-FarmBackup -Farm $farm -Backup $backup | Out-Null
        Get-FarmState $farm | Should -Be $original
    }

    It '復元に指定が無ければ一番新しい退避から戻す' {
        Backup-Farm -Farm $farm | Out-Null
        Remove-Item (Join-Path $farm 'java.exe')
        Start-Sleep -Milliseconds 20
        Backup-Farm -Farm $farm | Out-Null
        Remove-Item (Join-Path $farm 'rg.exe')
        Restore-FarmBackup -Farm $farm | Out-Null
        Get-FarmState $farm | Should -Be @($original | Where-Object { $_ -notlike 'java.exe*' })
    }

    It '復元の前にも今の farm を退避するので、復元そのものも取り消せる' {
        $backup = Backup-Farm -Farm $farm
        Remove-Item (Join-Path $farm 'java.exe')
        $beforeRestore = Get-FarmState $farm
        $result = Restore-FarmBackup -Farm $farm -Backup $backup
        Get-FarmState $result.PreviousKept | Should -Be $beforeRestore
    }

    It '最も古い退避を復元しても、その退避は消えない' {
        $first = Backup-Farm -Farm $farm
        1..2 | ForEach-Object { Start-Sleep -Milliseconds 20; Backup-Farm -Farm $farm | Out-Null }
        Restore-FarmBackup -Farm $farm -Backup $first | Out-Null
        Test-Path -LiteralPath $first | Should -BeTrue
    }

    It '存在しない退避を指定したら throw し、farm を変えない' {
        { Restore-FarmBackup -Farm $farm -Backup (Join-Path $root 'nothing') } | Should -Throw
        Get-FarmState $farm | Should -Be $original
    }

    It '全体の流れ: 変更を適用する前に退避し、適用後に復元すると元の全項目が戻る' {
        $wanted = @{ 'only.exe' = [pscustomobject]@{ File = 'only.exe'; Kind = 'Link'; Target = Join-Path $tools 'only.exe' } }
        New-Item -ItemType File -Path (Join-Path $tools 'only.exe') | Out-Null
        $changes = Get-FarmChanges -Farm $farm -Wanted $wanted
        $backup = Backup-Farm -Farm $farm
        Invoke-FarmChanges -Farm $farm -Changes $changes | Out-Null
        (Get-FarmState $farm).Count | Should -Be 1
        Restore-FarmBackup -Farm $farm -Backup $backup | Out-Null
        Get-FarmState $farm | Should -Be $original
    }
}

Describe 'Sync-MiseBinFarm.ps1(偽の mise と一時フォルダで子プロセスとして実行)' {
    BeforeAll {
        function Start-FarmSync {
            # Runs the real script in a child pwsh whose home, LOCALAPPDATA and mise are the fixtures.
            param([string[]]$Arguments = @(), [string]$From = $script:FakeHome)
            Push-Location $From
            try { $out = & pwsh -NoProfile -File (Join-Path $PSScriptRoot 'Sync-MiseBinFarm.ps1') @Arguments 2>&1 } finally { Pop-Location }
            [pscustomobject]@{ Code = $LASTEXITCODE; Text = ($out | Out-String) }
        }
        function Add-KeptLinks {
            # rg.exe and fd.exe already as the sync wants them, so one stale link is a small share of the farm.
            param([string]$Farm, [string]$Tools)
            foreach ($name in 'rg', 'fd') { New-TestLink (Join-Path $Farm "$name.exe") (Join-Path $Tools "$name.exe") }
        }
    }

    BeforeEach {
        $root = New-TestDir
        $script:FakeHome = Join-Path $root 'home'; $localAppData = Join-Path $root 'lad'
        $shims = Join-Path $localAppData 'mise\shims'; $farm = Join-Path $localAppData 'mise\bin'
        $v1 = Join-Path $root 'tools\v1'; $v2 = Join-Path $root 'tools\v2'
        New-Item -ItemType Directory -Path $script:FakeHome, $shims, $farm, $v1, $v2 | Out-Null
        foreach ($dir in $v1, $v2) { New-Item -ItemType File -Path (Join-Path $dir 'rg.exe'), (Join-Path $dir 'fd.exe') | Out-Null }
        New-Item -ItemType File -Path (Join-Path $shims 'rg.exe'), (Join-Path $shims 'fd.exe') | Out-Null
        # The fake mise lists the bin paths found in bins.txt of the folder it runs in.
        $fakeDir = New-TestDir
        Set-Content -LiteralPath (Join-Path $fakeDir 'mise.cmd') -Value '@type bins.txt' -Encoding ascii
        Set-Content -LiteralPath (Join-Path $script:FakeHome 'bins.txt') -Value $v1 -Encoding ascii
        $project = Join-Path $root 'project'; New-Item -ItemType Directory -Path $project | Out-Null
        Set-Content -LiteralPath (Join-Path $project 'bins.txt') -Value $v2 -Encoding ascii
        $env:PATH = "$fakeDir;$script:SavedPath"
        $savedEnv = @{ USERPROFILE = $env:USERPROFILE; LOCALAPPDATA = $env:LOCALAPPDATA }
        $env:USERPROFILE = $script:FakeHome; $env:LOCALAPPDATA = $localAppData
    }

    AfterEach {
        $env:PATH = $script:SavedPath
        $env:USERPROFILE = $savedEnv.USERPROFILE; $env:LOCALAPPDATA = $savedEnv.LOCALAPPDATA
    }

    It '変更があれば書く前に退避し、-Restore で退避した時点の全項目に戻る' {
        New-TestLink (Join-Path $farm 'old.exe') (Join-Path $root 'tools\old.exe')
        Add-KeptLinks -Farm $farm -Tools $v1
        $before = Get-FarmState $farm
        (Start-FarmSync -Arguments @('-Farm', $farm)).Code | Should -Be 0
        Get-FarmState $farm | Should -Not -Be $before
        @(Get-FarmBackup -Farm $farm).Count | Should -Be 1
        Get-FarmState @(Get-FarmBackup -Farm $farm)[0] | Should -Be $before
        (Start-FarmSync -Arguments @('-Farm', $farm, '-Restore')).Code | Should -Be 0
        Get-FarmState $farm | Should -Be $before
    }

    It '変更が無ければ退避を作らない' {
        Start-FarmSync -Arguments @('-Farm', $farm) | Out-Null
        Get-FarmBackup -Farm $farm | ForEach-Object { Remove-Item -LiteralPath $_ -Recurse -Force }
        $state = Get-FarmState $farm
        (Start-FarmSync -Arguments @('-Farm', $farm)).Code | Should -Be 0
        @(Get-FarmBackup -Farm $farm).Count | Should -Be 0
        Get-FarmState $farm | Should -Be $state
    }

    It '実行するフォルダの設定が違っても、リンク先はグローバル側の設定で決まる' {
        Start-FarmSync -Arguments @('-Farm', $farm) -From (Join-Path $root 'project') | Out-Null
        (Get-Item -LiteralPath (Join-Path $farm 'rg.exe')).Target | Should -Be (Join-Path $root 'tools\v1\rg.exe')
    }

    It '-From だけで -Restore が無ければ失敗し、farm に触れない' {
        New-TestLink (Join-Path $farm 'old.exe') (Join-Path $root 'tools\\old.exe')
        $state = Get-FarmState $farm
        $result = Start-FarmSync -Arguments @('-Farm', $farm, '-From', (Join-Path $root 'anything'))
        $result.Code | Should -Not -Be 0
        $result.Text | Should -BeLike '*-Restore*'
        Get-FarmState $farm | Should -Be $state
    }

    It 'mise が bin パスを返さなければ失敗し、farm にも退避にも触れない' {
        New-TestLink (Join-Path $farm 'old.exe') (Join-Path $root 'tools\old.exe')
        $state = Get-FarmState $farm
        Clear-Content -LiteralPath (Join-Path $script:FakeHome 'bins.txt')
        $result = Start-FarmSync -Arguments @('-Farm', $farm)
        $result.Code | Should -Not -Be 0
        $result.Text | Should -BeLike '*gave no bin path*'
        Get-FarmState $farm | Should -Be $state
        @(Get-FarmBackup -Farm $farm).Count | Should -Be 0
    }

    It 'mise が返した bin パスが存在しなければ、その場所を示して失敗し、farm にも退避にも触れない' {
        New-TestLink (Join-Path $farm 'old.exe') (Join-Path $root 'tools\old.exe')
        $state = Get-FarmState $farm
        $gone = Join-Path $root 'tools\gone'
        Set-Content -LiteralPath (Join-Path $script:FakeHome 'bins.txt') -Value $gone -Encoding ascii
        $result = Start-FarmSync -Arguments @('-Farm', $farm)
        $result.Code | Should -Not -Be 0
        $result.Text | Should -BeLike "*$gone*"
        Get-FarmState $farm | Should -Be $state
        @(Get-FarmBackup -Farm $farm).Count | Should -Be 0
    }

    It '計画が farm の項目を全部消すなら失敗し、farm にも退避にも触れない' {
        New-TestLink (Join-Path $farm 'old.exe') (Join-Path $root 'tools\old.exe')
        $state = Get-FarmState $farm
        $nothing = Join-Path $root 'tools\nothing'; New-Item -ItemType Directory -Path $nothing | Out-Null
        Set-Content -LiteralPath (Join-Path $script:FakeHome 'bins.txt') -Value $nothing -Encoding ascii
        $result = Start-FarmSync -Arguments @('-Farm', $farm)
        $result.Code | Should -Not -Be 0
        $result.Text | Should -BeLike '*every*'
        Get-FarmState $farm | Should -Be $state
        @(Get-FarmBackup -Farm $farm).Count | Should -Be 0
    }

    It '一部しか返さない mise の答えで半分を超えて消す計画は失敗し、farm にも退避にも触れない。-AllowLargePrune なら通る' {
        1..3 | ForEach-Object { New-TestLink (Join-Path $farm "old$_.exe") (Join-Path $root "tools\old$_.exe") }
        $state = Get-FarmState $farm
        $result = Start-FarmSync -Arguments @('-Farm', $farm)
        $result.Code | Should -Not -Be 0
        $result.Text | Should -BeLike '*-AllowLargePrune*'
        Get-FarmState $farm | Should -Be $state
        @(Get-FarmBackup -Farm $farm).Count | Should -Be 0
        (Start-FarmSync -Arguments @('-Farm', $farm, '-AllowLargePrune')).Code | Should -Be 0
        @(Get-FarmBackup -Farm $farm).Count | Should -Be 1
        Get-FarmState @(Get-FarmBackup -Farm $farm)[0] | Should -Be $state
    }

    It '-WhatIf は何も書かず、退避も作らない' {
        New-TestLink (Join-Path $farm 'old.exe') (Join-Path $root 'tools\old.exe')
        Add-KeptLinks -Farm $farm -Tools $v1
        $state = Get-FarmState $farm
        $result = Start-FarmSync -Arguments @('-Farm', $farm, '-WhatIf')
        $result.Code | Should -Be 0
        $result.Text | Should -BeLike '*What if*'
        $result.Text | Should -Not -BeLike '*copied to*'
        Get-FarmState $farm | Should -Be $state
        @(Get-FarmBackup -Farm $farm).Count | Should -Be 0
    }

    It '-Restore -WhatIf は farm を変えず、復元前の退避も作らない' {
        New-TestLink (Join-Path $farm 'old.exe') (Join-Path $root 'tools\old.exe')
        Add-KeptLinks -Farm $farm -Tools $v1
        Start-FarmSync -Arguments @('-Farm', $farm) | Out-Null
        $state = Get-FarmState $farm
        $backups = @(Get-FarmBackup -Farm $farm)
        $result = Start-FarmSync -Arguments @('-Farm', $farm, '-Restore', '-WhatIf')
        $result.Code | Should -Be 0
        $result.Text | Should -Not -BeLike '*restored from*'
        Get-FarmState $farm | Should -Be $state
        @(Get-FarmBackup -Farm $farm) | Should -Be $backups
    }

    It '綴りを誤ったスイッチは失敗し、同期を走らせない' {
        New-TestLink (Join-Path $farm 'old.exe') (Join-Path $root 'tools\old.exe')
        Add-KeptLinks -Farm $farm -Tools $v1
        $state = Get-FarmState $farm
        $result = Start-FarmSync -Arguments @('-Farm', $farm, '-Restroe')
        $result.Code | Should -Not -Be 0
        $result.Text | Should -BeLike '*Restroe*'
        Get-FarmState $farm | Should -Be $state
        @(Get-FarmBackup -Farm $farm).Count | Should -Be 0
    }

    It '-Restore -From に、この farm の退避でないフォルダを渡すと失敗し、farm に触れない' {
        New-TestLink (Join-Path $farm 'old.exe') (Join-Path $root 'tools\old.exe')
        $state = Get-FarmState $farm
        $foreign = Join-Path $root 'foreign'; New-Item -ItemType Directory -Path $foreign | Out-Null
        New-Item -ItemType File -Path (Join-Path $foreign 'evil.exe') | Out-Null
        $result = Start-FarmSync -Arguments @('-Farm', $farm, '-Restore', '-From', $foreign)
        $result.Code | Should -Not -Be 0
        Get-FarmState $farm | Should -Be $state
    }
}
