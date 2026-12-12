BeforeAll {
    . $PSScriptRoot/New-Password.ps1
}

Describe 'New-Password' {
    It '長さを省くと 32 文字' {
        (New-Password).Length | Should -Be 32
    }

    It '指定した長さで作る' {
        (New-Password 8).Length | Should -Be 8
        (New-Password -Length 100).Length | Should -Be 100
    }

    It '使う文字は 16 進の小文字だけ' {
        New-Password 200 | Should -MatchExactly '^[0-9a-f]{200}$'
    }

    It '同じ時刻に 2 回作っても別の値になる（時刻から導かない）' {
        Mock Get-Date { [datetime]'2026-01-02T03:04:05' }
        New-Password | Should -Not -Be (New-Password)
    }

    It '長さ 0 は空文字' {
        New-Password 0 | Should -BeExactly ''
    }
}
