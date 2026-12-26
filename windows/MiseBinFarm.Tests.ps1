BeforeAll {
    . $PSScriptRoot/MiseBinFarm.ps1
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
