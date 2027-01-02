BeforeAll {
    . $PSScriptRoot/PathEntry.ps1

    function New-EnvItem([string]$Name, [string]$Value) {
        [pscustomobject]@{ Name = $Name; Value = $Value }
    }
}

Describe 'Normalize-ToEnvPlaceholder' {
    BeforeAll {
        # Longest value first, the order Get-EnvMap hands over.
        $map = @(
            (New-EnvItem 'LOCALAPPDATA' 'C:\Users\u\AppData\Local'),
            (New-EnvItem 'USERPROFILE' 'C:\Users\u'),
            (New-EnvItem 'HOMEDRIVE' 'C:')
        )
    }

    It '変数の値で始まるパスは %NAME%\残り に直し、小文字にする' {
        Normalize-ToEnvPlaceholder 'C:\Users\u\AppData\Local\mise\bin' $map | Should -Be '%localappdata%\mise\bin'
    }

    It '値との比較は大文字小文字を区別しない' {
        Normalize-ToEnvPlaceholder 'c:\users\U\.cargo\bin' $map | Should -Be '%userprofile%\.cargo\bin'
    }

    It '値そのものなら %NAME% だけにする' {
        Normalize-ToEnvPlaceholder 'C:\Users\u\' $map | Should -Be '%userprofile%'
    }

    It '並びの先にある変数が勝つ（長い値を先に並べれば、長い一致が選ばれる）' {
        $reversed = @($map[2], $map[1], $map[0])
        Normalize-ToEnvPlaceholder 'C:\Users\u\AppData\Local\mise\bin' $reversed |
            Should -Be '%homedrive%\users\u\appdata\local\mise\bin'
    }

    It 'どの値でも始まらなければ、末尾の区切りを落として小文字にする' {
        Normalize-ToEnvPlaceholder 'D:\Tools\Bin\' $map | Should -Be 'd:\tools\bin'
    }

    It '前後の空白は落とす' {
        Normalize-ToEnvPlaceholder '  D:\Tools  ' $map | Should -Be 'd:\tools'
    }

    It '空の行と空白だけの行は $null' {
        Normalize-ToEnvPlaceholder '' $map | Should -BeNullOrEmpty
        Normalize-ToEnvPlaceholder '   ' $map | Should -BeNullOrEmpty
    }

    It '値が空の変数は飛ばす' {
        Normalize-ToEnvPlaceholder 'D:\Tools' @((New-EnvItem 'EMPTY' ''), (New-EnvItem 'T' 'D:\Tools')) | Should -Be '%t%'
    }

    It '登録された %NAME% は、いまの環境の値に開いてから直す' {
        $env:PATHENTRY_TEST_ROOT = 'D:\Root'
        try {
            Normalize-ToEnvPlaceholder '%PATHENTRY_TEST_ROOT%\bin' @(New-EnvItem 'R' 'D:\Root') | Should -Be '%r%\bin'
        } finally {
            Remove-Item Env:PATHENTRY_TEST_ROOT
        }
    }

    It '値がフォルダ名の途中で切れていても一致として扱う' {
        Normalize-ToEnvPlaceholder 'C:\Program Files\Git' @(New-EnvItem 'P' 'C:\Pro') | Should -Be '%p%\gram files\git'
    }
}

Describe 'Normalize-ToResolve' {
    It '在るフォルダは実際のパスに直し、末尾の区切りを落として小文字にする' {
        $dir = Join-Path $TestDrive 'Tools'
        New-Item -ItemType Directory -Path $dir | Out-Null
        Normalize-ToResolve "$dir\" | Should -Be $dir.ToLowerInvariant()
    }

    It '. と .. を含むパスは、在れば畳む' {
        $dir = Join-Path $TestDrive 'Folded'
        New-Item -ItemType Directory -Path $dir | Out-Null
        Normalize-ToResolve "$dir\.\..\Folded" | Should -Be $dir.ToLowerInvariant()
    }

    It '無いパスは、変数を開いた形のまま小文字にする' {
        $env:PATHENTRY_TEST_ROOT = 'Q:\Nowhere'
        try {
            Normalize-ToResolve '%PATHENTRY_TEST_ROOT%\Bin\' | Should -Be 'q:\nowhere\bin'
        } finally {
            Remove-Item Env:PATHENTRY_TEST_ROOT
        }
    }

    It '空の行と空白だけの行は $null' {
        Normalize-ToResolve '' | Should -BeNullOrEmpty
        Normalize-ToResolve '   ' | Should -BeNullOrEmpty
    }
}

Describe 'Get-EnvMap' {
    It '値が長い変数から順に返し、値が空の変数は含めない' {
        $values = @(Get-EnvMap | ForEach-Object { $_.Value.Length })
        $values | Should -Not -Contain 0
        $values | Should -Be ($values | Sort-Object -Descending)
    }
}
