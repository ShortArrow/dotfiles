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
}
