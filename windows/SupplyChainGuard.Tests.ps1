BeforeAll {
    . $PSScriptRoot/SupplyChainGuard.ps1
}

Describe 'Find-WeakenedGuard' {
    It '守りを切る設定が無ければ何も返さない' {
        Find-WeakenedGuard -ConfigText "[tools]`nnode = `"latest`"`n[settings]`nminimum_release_age = `"7d`"" |
            Should -BeNullOrEmpty
    }

    It 'npm.package_manager = "npm" を見つける' {
        Find-WeakenedGuard -ConfigText 'npm.package_manager = "npm"' | Should -BeLike '*bypasses aube*'
    }

    It 'lowDownloadThreshold = 0 を見つける' {
        Find-WeakenedGuard -ConfigText 'lowDownloadThreshold=0' | Should -BeLike '*disables the download-count guard*'
    }

    It 'minimum_release_age は 0 でも "0d" でも見つける' {
        Find-WeakenedGuard -ConfigText 'minimum_release_age = 0' | Should -BeLike '*the moment they are published*'
        Find-WeakenedGuard -ConfigText 'minimum_release_age = "0d"' | Should -BeLike '*the moment they are published*'
    }

    It '0 で始まらない日数は見逃さず、切ったとも言わない' {
        Find-WeakenedGuard -ConfigText 'minimum_release_age = "10d"' | Should -BeNullOrEmpty
    }

    It '切る設定が 3 つあれば 3 つ返す' {
        $text = "npm.package_manager = `"npm`"`nlowDownloadThreshold = 0`nminimum_release_age = 0"
        @(Find-WeakenedGuard -ConfigText $text).Count | Should -Be 3
    }

    # The three cases below record what the patterns do today; they are not
    # a statement that it is right.
    It 'コメントにした行も、切ったものとして数える' {
        Find-WeakenedGuard -ConfigText '# minimum_release_age = 0' | Should -Not -BeNullOrEmpty
    }

    It '一重引用符で書いた値は見つけない' {
        Find-WeakenedGuard -ConfigText "minimum_release_age = '0d'" | Should -BeNullOrEmpty
        Find-WeakenedGuard -ConfigText "npm.package_manager = 'npm'" | Should -BeNullOrEmpty
    }

    It '表の見出しの下に書いた package_manager は見つけない' {
        Find-WeakenedGuard -ConfigText "[settings.npm]`npackage_manager = `"npm`"" | Should -BeNullOrEmpty
    }
}

Describe 'Get-DeclaredNpmTool' {
    It '"npm:名前" = の行から名前を取り出す' {
        $text = "[tools]`nnode = `"latest`"`n`"npm:@scope/pkg`" = `"latest`"`n  `"npm:plain`" = `"1.2.3`""
        Get-DeclaredNpmTool -ConfigText $text | Should -Be '@scope/pkg', 'plain'
    }

    It 'npm の道具が無ければ何も返さない' {
        Get-DeclaredNpmTool -ConfigText "[tools]`nnode = `"latest`"" | Should -BeNullOrEmpty
    }

    It '行の途中にある "npm:..." は数えない' {
        Get-DeclaredNpmTool -ConfigText 'x = { "npm:inner" = "1" }' | Should -BeNullOrEmpty
    }
}
