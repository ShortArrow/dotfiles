BeforeAll {
    . $PSScriptRoot/Merge-JsonSettings.ps1
}

Describe 'Merge-JsonSettings' {
    Context '共有キーを持ち込む' {
        It 'settings 側に無いキーを sample から追加する' {
            $current = @{}
            $sample = @{ attribution = @{ commit = ''; sessionUrl = $false } }

            $merged = Merge-JsonSettings -Current $current -Sample $sample

            $merged.attribution.commit | Should -Be ''
            $merged.attribution.sessionUrl | Should -BeFalse
        }

        It 'sample の値で settings 側の古い値を上書きする' {
            $current = @{ attribution = @{ sessionUrl = $true } }
            $sample = @{ attribution = @{ sessionUrl = $false } }

            $merged = Merge-JsonSettings -Current $current -Sample $sample

            $merged.attribution.sessionUrl | Should -BeFalse
        }

        It 'sample が知らない兄弟キーは settings 側を残す' {
            $current = @{ attribution = @{ pr = 'keep me' } }
            $sample = @{ attribution = @{ commit = '' } }

            $merged = Merge-JsonSettings -Current $current -Sample $sample

            $merged.attribution.pr | Should -Be 'keep me'
            $merged.attribution.commit | Should -Be ''
        }
    }

    Context 'マシン固有の設定を守る' {
        It 'sample に無いトップレベルキーへは触れない' {
            $current = @{
                permissions = @{ allow = @('Bash(git:*)', 'WebSearch') }
                model       = 'opus'
            }
            $sample = @{ attribution = @{ commit = '' } }

            $merged = Merge-JsonSettings -Current $current -Sample $sample

            $merged.permissions.allow | Should -HaveCount 2
            $merged.model | Should -Be 'opus'
        }

        It '保護キーは sample が持っていても上書きしない' {
            $current = @{ permissions = @{ allow = @('Bash(git:*)') } }
            $sample = @{ permissions = @{ allow = @('Bash(rm:*)') } }

            $merged = Merge-JsonSettings -Current $current -Sample $sample -ProtectedKeys @('permissions')

            $merged.permissions.allow | Should -Be @('Bash(git:*)')
        }
    }

    Context 'Windows Terminal の形' {
        It 'profiles.defaults を持ち込み、UUID 付きの profiles.list と defaultProfile は残す' {
            $current = @{
                defaultProfile = '{574e775e-4f2a-5b96-ac1e-a2962a402336}'
                profiles       = @{
                    defaults = @{}
                    list     = @(@{ guid = '{574e775e-4f2a-5b96-ac1e-a2962a402336}'; name = 'PowerShell' })
                }
            }
            $sample = @{ profiles = @{ defaults = @{ font = @{ face = 'JetBrainsMonoNL Nerd Font' } } } }

            $merged = Merge-JsonSettings -Current $current -Sample $sample

            $merged.profiles.defaults.font.face | Should -Be 'JetBrainsMonoNL Nerd Font'
            $merged.profiles.list | Should -HaveCount 1
            $merged.profiles.list[0].name | Should -Be 'PowerShell'
            $merged.defaultProfile | Should -Be '{574e775e-4f2a-5b96-ac1e-a2962a402336}'
        }
    }

    Context '配列を持つキー' {
        It 'hooks は sample の定義でまるごと置き換える' {
            $current = @{ hooks = @{ PreToolUse = @(@{ matcher = 'Bash'; hooks = @(@{ type = 'command'; command = 'old' }) }) } }
            $sample = @{ hooks = @{ PreToolUse = @(@{ matcher = 'Bash'; hooks = @(@{ type = 'command'; command = 'new' }) }) } }

            $merged = Merge-JsonSettings -Current $current -Sample $sample

            $merged.hooks.PreToolUse[0].hooks[0].command | Should -Be 'new'
        }

        It 'settings が hooks を持たなくても sample から作る' {
            $current = @{ model = 'opus' }
            $sample = @{ hooks = @{ PreToolUse = @(@{ matcher = 'Bash' }) } }

            $merged = Merge-JsonSettings -Current $current -Sample $sample

            $merged.hooks.PreToolUse[0].matcher | Should -Be 'Bash'
            $merged.model | Should -Be 'opus'
        }
    }

    Context '手で足された hook を残す' {
        BeforeAll {
            function New-Entry($Matcher, $Command) {
                @{ matcher = $Matcher; hooks = @(@{ type = 'command'; command = $Command }) }
            }
        }

        It '他のツールが足した hook は、sample の hook の後ろに残る' {
            $current = @{ hooks = @{ PreToolUse = @(New-Entry 'Bash' 'mine'; New-Entry 'Bash' 'foreign') } }
            $sample = @{ hooks = @{ PreToolUse = @(New-Entry 'Bash' 'mine') } }

            $merged = Merge-JsonSettings -Current $current -Sample $sample -AppliedHooks @{}

            $commands = @($merged.hooks.PreToolUse | ForEach-Object { $_.hooks } | ForEach-Object { $_.command })
            $commands | Should -Be @('mine', 'foreign')
        }

        It '同じ matcher の組に入り、別の matcher の hook は自分の組のまま残る' {
            $current = @{ hooks = @{ PreToolUse = @(New-Entry 'Bash' 'mine'; New-Entry 'Bash' 'foreign'; New-Entry 'Edit' 'other') } }
            $sample = @{ hooks = @{ PreToolUse = @(New-Entry 'Bash' 'mine') } }

            $merged = Merge-JsonSettings -Current $current -Sample $sample -AppliedHooks @{}

            @($merged.hooks.PreToolUse).Count | Should -Be 2
            @($merged.hooks.PreToolUse[0].hooks).Count | Should -Be 2
            $merged.hooks.PreToolUse[1].matcher | Should -Be 'Edit'
        }

        It 'sample が持たない event の hook も残る' {
            $current = @{ hooks = @{ Stop = @(@{ hooks = @(@{ type = 'command'; command = 'foreign-stop' }) }) } }
            $sample = @{ hooks = @{ PreToolUse = @(New-Entry 'Bash' 'mine') } }

            $merged = Merge-JsonSettings -Current $current -Sample $sample -AppliedHooks @{}

            $merged.hooks.Stop[0].hooks[0].command | Should -Be 'foreign-stop'
            $merged.hooks.PreToolUse[0].hooks[0].command | Should -Be 'mine'
        }

        It '二度かけても sample の hook は増えない' {
            $current = @{ hooks = @{ PreToolUse = @(New-Entry 'Bash' 'foreign') } }
            $sample = @{ hooks = @{ PreToolUse = @(New-Entry 'Bash' 'mine') } }

            $once = Merge-JsonSettings -Current $current -Sample $sample -AppliedHooks @{}
            $twice = Merge-JsonSettings -Current $once -Sample $sample -AppliedHooks $sample.hooks

            (ConvertTo-CanonicalJson -InputObject $twice) | Should -Be (ConvertTo-CanonicalJson -InputObject $once)
        }

        It '前の apply が入れて sample がもう持たない hook は消える' {
            $current = @{ hooks = @{ PreToolUse = @(New-Entry 'Bash' 'retired'; New-Entry 'Bash' 'foreign') } }
            $sample = @{ hooks = @{ PreToolUse = @(New-Entry 'Bash' 'mine') } }
            $applied = @{ PreToolUse = @(New-Entry 'Bash' 'retired') }

            $merged = Merge-JsonSettings -Current $current -Sample $sample -AppliedHooks $applied

            $commands = @($merged.hooks.PreToolUse | ForEach-Object { $_.hooks } | ForEach-Object { $_.command })
            $commands | Should -Be @('mine', 'foreign')
        }

        It 'command の道が変わった hook は、古い道が消えて新しい道が入る' {
            $current = @{ hooks = @{ PreToolUse = @(New-Entry 'Bash' 'bash ~/.claude/old.sh') } }
            $sample = @{ hooks = @{ PreToolUse = @(New-Entry 'Bash' 'bash ~/.claude/new.sh') } }
            $applied = @{ PreToolUse = @(New-Entry 'Bash' 'bash ~/.claude/old.sh') }

            $merged = Merge-JsonSettings -Current $current -Sample $sample -AppliedHooks $applied

            @($merged.hooks.PreToolUse.hooks.command) | Should -Be @('bash ~/.claude/new.sh')
        }

        It '記録が無い最初の apply は、sample に無い hook を全部残す' {
            $current = @{ hooks = @{ PreToolUse = @(New-Entry 'Bash' 'foreign-1'; New-Entry 'Bash' 'foreign-2'; New-Entry 'Edit' 'foreign-3') } }
            $sample = @{ hooks = @{ PreToolUse = @(New-Entry 'Bash' 'mine') } }

            $merged = Merge-JsonSettings -Current $current -Sample $sample -AppliedHooks @{}

            @($merged.hooks.PreToolUse.hooks.command) | Should -Be @('mine', 'foreign-1', 'foreign-2', 'foreign-3')
        }

        It 'hooks を持たない組が sample にあっても、残す hook だけが入る' {
            $current = @{ hooks = @{ PreToolUse = @(New-Entry 'Bash' 'foreign') } }
            $sample = @{ hooks = @{ PreToolUse = @(@{ matcher = 'Bash' }) } }

            $merged = Merge-JsonSettings -Current $current -Sample $sample -AppliedHooks @{}

            @($merged.hooks.PreToolUse[0].hooks).Count | Should -Be 1
            $merged.hooks.PreToolUse[0].hooks[0].command | Should -Be 'foreign'
        }

        It 'MATCHER-CASE: a foreign group whose matcher differs in letter case keeps its own group' {
            $current = @{ hooks = @{ PreToolUse = @(New-Entry 'Bash' 'mine'; New-Entry 'bash' 'foreign') } }
            $sample = @{ hooks = @{ PreToolUse = @(New-Entry 'Bash' 'mine') } }

            $merged = Merge-JsonSettings -Current $current -Sample $sample -AppliedHooks @{}

            @($merged.hooks.PreToolUse).Count | Should -Be 2
            $merged.hooks.PreToolUse[0].matcher | Should -Be 'Bash'
            @($merged.hooks.PreToolUse[0].hooks).Count | Should -Be 1
            $merged.hooks.PreToolUse[1].matcher | Should -Be 'bash'
        }

        It 'SAME-IDENTITY-OTHER-TIMEOUT: a hook with the sample hook identity takes the sample form, timeout included' {
            $mine = @{ matcher = 'Bash'; hooks = @(@{ type = 'command'; command = 'mine'; timeout = 30 }) }
            $edited = @{ matcher = 'Bash'; hooks = @(@{ type = 'command'; command = 'mine'; timeout = 5 }) }

            $merged = Merge-JsonSettings -Current @{ hooks = @{ PreToolUse = @($edited) } } -Sample @{ hooks = @{ PreToolUse = @($mine) } } -AppliedHooks @{}

            @($merged.hooks.PreToolUse.hooks).Count | Should -Be 1
            $merged.hooks.PreToolUse[0].hooks[0].timeout | Should -Be 30
        }

        It 'IDENTICAL-FOREIGN: two identical foreign hooks both stay' {
            $current = @{ hooks = @{ PreToolUse = @(New-Entry 'Bash' 'foreign'; New-Entry 'Bash' 'foreign') } }
            $sample = @{ hooks = @{ PreToolUse = @(New-Entry 'Bash' 'mine') } }

            $merged = Merge-JsonSettings -Current $current -Sample $sample -AppliedHooks @{}

            @($merged.hooks.PreToolUse.hooks.command | Where-Object { $_ -eq 'foreign' }).Count | Should -Be 2
        }

        It 'VARIANT-COPY: a copy of a sample hook that differs in spacing stays beside the original' {
            $current = @{ hooks = @{ PreToolUse = @(New-Entry 'Bash' 'bash  ~/.claude/x.sh') } }
            $sample = @{ hooks = @{ PreToolUse = @(New-Entry 'Bash' 'bash ~/.claude/x.sh') } }

            $merged = Merge-JsonSettings -Current $current -Sample $sample -AppliedHooks @{}

            @($merged.hooks.PreToolUse.hooks.command) | Should -Be @('bash ~/.claude/x.sh', 'bash  ~/.claude/x.sh')
        }

        It 'Current を書き換えない' {
            $current = @{ hooks = @{ PreToolUse = @(New-Entry 'Bash' 'foreign') } }
            $sample = @{ hooks = @{ PreToolUse = @(New-Entry 'Bash' 'mine') } }

            Merge-JsonSettings -Current $current -Sample $sample -AppliedHooks @{} | Out-Null

            @($current.hooks.PreToolUse[0].hooks).Count | Should -Be 1
            $current.hooks.PreToolUse[0].hooks[0].command | Should -Be 'foreign'
        }
    }

    Context '変化の有無を判定できる' {
        It 'キーの並びが違うだけの二つを同じとみなす' {
            $a = @{ attribution = @{ commit = ''; pr = '' }; model = 'opus' }
            $b = @{ model = 'opus'; attribution = @{ pr = ''; commit = '' } }

            ConvertTo-CanonicalJson -InputObject $a |
                Should -Be (ConvertTo-CanonicalJson -InputObject $b)
        }

        It '値が違えば別物とみなす' {
            $a = @{ attribution = @{ sessionUrl = $false } }
            $b = @{ attribution = @{ sessionUrl = $true } }

            ConvertTo-CanonicalJson -InputObject $a |
                Should -Not -Be (ConvertTo-CanonicalJson -InputObject $b)
        }

        It '配列の順序は意味を持つので区別する' {
            $a = @{ hooks = @('first', 'second') }
            $b = @{ hooks = @('second', 'first') }

            ConvertTo-CanonicalJson -InputObject $a |
                Should -Not -Be (ConvertTo-CanonicalJson -InputObject $b)
        }

        It 'マージを二度かけても結果が変わらない' {
            $current = @{ permissions = @{ allow = @('Bash(git:*)') }; model = 'opus' }
            $sample = @{ attribution = @{ sessionUrl = $false } }

            $once = Merge-JsonSettings -Current $current -Sample $sample
            $twice = Merge-JsonSettings -Current $once -Sample $sample

            ConvertTo-CanonicalJson -InputObject $once |
                Should -Be (ConvertTo-CanonicalJson -InputObject $twice)
        }
    }

    Context '入力を壊さない' {
        It '渡された Current を書き換えない' {
            $current = @{ attribution = @{ sessionUrl = $true } }
            $sample = @{ attribution = @{ sessionUrl = $false } }

            Merge-JsonSettings -Current $current -Sample $sample | Out-Null

            $current.attribution.sessionUrl | Should -BeTrue
        }
    }
}

Describe 'Convert-SettingsLinkToFile' {
    BeforeEach {
        $dir = Join-Path $TestDrive ([guid]::NewGuid())
        New-Item -ItemType Directory -Path $dir | Out-Null
        $target = Join-Path $dir 'repo-settings.json'
        $settings = Join-Path $dir 'settings.json'
    }

    It 'リンクを、リンク先と同じ内容の普通のファイルに置き換え、リンク先は残す' {
        Set-Content -LiteralPath $target -Value '{"a":1}' -NoNewline
        New-Item -ItemType SymbolicLink -Path $settings -Target $target | Out-Null

        Convert-SettingsLinkToFile -Path $settings -FallbackContent '{"fallback":true}' | Should -Be 'converted'

        (Get-Item -LiteralPath $settings).LinkType | Should -BeNullOrEmpty
        Get-Content -LiteralPath $settings -Raw | Should -Be '{"a":1}'
        Get-Content -LiteralPath $target -Raw | Should -Be '{"a":1}'
    }

    It 'リンク先が無いときは FallbackContent で普通のファイルを作る' {
        Set-Content -LiteralPath $target -Value '{}' -NoNewline
        New-Item -ItemType SymbolicLink -Path $settings -Target $target | Out-Null
        Remove-Item -LiteralPath $target

        Convert-SettingsLinkToFile -Path $settings -FallbackContent '{"fallback":true}' | Should -Be 'converted'

        (Get-Item -LiteralPath $settings).LinkType | Should -BeNullOrEmpty
        Get-Content -LiteralPath $settings -Raw | Should -Be '{"fallback":true}'
        Test-Path -LiteralPath $target | Should -BeFalse
    }

    It '普通のファイルには触れない' {
        Set-Content -LiteralPath $settings -Value '{"mine":1}' -NoNewline

        Convert-SettingsLinkToFile -Path $settings -FallbackContent '{"fallback":true}' | Should -Be 'noop'

        Get-Content -LiteralPath $settings -Raw | Should -Be '{"mine":1}'
    }

    It 'ファイルが無ければ何も作らない' {
        Convert-SettingsLinkToFile -Path $settings -FallbackContent '{"fallback":true}' | Should -Be 'noop'

        Test-Path -LiteralPath $settings | Should -BeFalse
    }
}

Describe 'Update-JsonSettingsFile and the hooks record' {
    BeforeAll {
        function Write-DotfileOk { param($Message) }
        function Write-DotfileWarn { param($Message) [void]$script:warnings.Add($Message) }
        function Write-Json($Path, $Value) { Set-Content -LiteralPath $Path -Value ($Value | ConvertTo-Json -Depth 20) -Encoding UTF8 }
        function New-Entry($Command) { @{ matcher = 'Bash'; hooks = @(@{ type = 'command'; command = $Command }) } }
        function Commands($Path) {
            @((Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json).hooks.PreToolUse | ForEach-Object { $_.hooks } | ForEach-Object { $_.command })
        }
    }

    BeforeEach {
        $script:warnings = [System.Collections.ArrayList]::new()
        $script:dir = Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $script:dir | Out-Null
        $script:settings = Join-Path $script:dir 'settings.json'
        $script:sample = Join-Path $script:dir 'sample.json'
        $script:record = Join-Path $script:dir 'settings.hooks.applied.json'
    }

    AfterEach {
        Remove-Item -LiteralPath $script:dir -Recurse -Force
    }

    It '他のツールが足した hook は apply の後も残り、二度目の apply は何も変えない' {
        Write-Json $script:sample @{ hooks = @{ PreToolUse = @(New-Entry 'mine') } }
        Write-Json $script:settings @{ hooks = @{ PreToolUse = @(New-Entry 'mine'; New-Entry 'foreign') } }

        $first = Update-JsonSettingsFile -SettingsPath $script:settings -SamplePath $script:sample -HooksRecordPath $script:record
        $second = Update-JsonSettingsFile -SettingsPath $script:settings -SamplePath $script:sample -HooksRecordPath $script:record

        Commands $script:settings | Should -Be @('mine', 'foreign')
        $second | Should -Be 'noop'
        Test-Path -LiteralPath $script:record | Should -BeTrue
    }

    It 'sample から外れた hook は、記録があれば消え、他のツールの hook は残る' {
        Write-Json $script:sample @{ hooks = @{ PreToolUse = @(New-Entry 'old') } }
        Write-Json $script:settings @{ hooks = @{ PreToolUse = @(New-Entry 'old'; New-Entry 'foreign') } }
        Update-JsonSettingsFile -SettingsPath $script:settings -SamplePath $script:sample -HooksRecordPath $script:record | Out-Null

        Write-Json $script:sample @{ hooks = @{ PreToolUse = @(New-Entry 'new') } }
        Update-JsonSettingsFile -SettingsPath $script:settings -SamplePath $script:sample -HooksRecordPath $script:record | Out-Null

        Commands $script:settings | Should -Be @('new', 'foreign')
    }

    It '記録が壊れていても apply は止まらず、残すべき hook は残る' {
        Write-Json $script:sample @{ hooks = @{ PreToolUse = @(New-Entry 'mine') } }
        Write-Json $script:settings @{ hooks = @{ PreToolUse = @(New-Entry 'mine'; New-Entry 'foreign') } }
        Set-Content -LiteralPath $script:record -Value 'not json'

        Update-JsonSettingsFile -SettingsPath $script:settings -SamplePath $script:sample -HooksRecordPath $script:record | Out-Null

        Commands $script:settings | Should -Be @('mine', 'foreign')
        { Get-Content -LiteralPath $script:record -Raw | ConvertFrom-Json } | Should -Not -Throw
    }

    It 'FAILED-WRITE: when the settings file cannot be written the record is not written' {
        Write-Json $script:sample @{ hooks = @{ PreToolUse = @(New-Entry 'mine') } }
        Write-Json $script:settings @{ hooks = @{ PreToolUse = @(New-Entry 'foreign') } }
        Set-ItemProperty -LiteralPath $script:settings -Name IsReadOnly -Value $true

        { Update-JsonSettingsFile -SettingsPath $script:settings -SamplePath $script:sample -HooksRecordPath $script:record } | Should -Throw

        Test-Path -LiteralPath $script:record | Should -BeFalse
        Set-ItemProperty -LiteralPath $script:settings -Name IsReadOnly -Value $false
    }

    It 'LEGACY-SEED: with no record, the hooks an older repository wrote are known as the repository''s and leave' {
        $legacy = Join-Path $script:dir 'legacy.json'
        Write-Json $legacy @{ PreToolUse = @(New-Entry 'old') }
        Write-Json $script:sample @{ hooks = @{ PreToolUse = @(New-Entry 'new') } }
        Write-Json $script:settings @{ hooks = @{ PreToolUse = @(New-Entry 'old'; New-Entry 'foreign') } }

        Update-JsonSettingsFile -SettingsPath $script:settings -SamplePath $script:sample -HooksRecordPath $script:record -LegacyHooksPath $legacy | Out-Null

        Commands $script:settings | Should -Be @('new', 'foreign')
    }

    It 'LEGACY-WITH-RECORD: after an apply that wrote a record, the old repository hooks still leave' {
        $legacy = Join-Path $script:dir 'legacy.json'
        Write-Json $legacy @{ PreToolUse = @(New-Entry 'old') }
        Write-Json $script:sample @{ hooks = @{ PreToolUse = @(New-Entry 'new') } }
        Write-Json $script:record @{ PreToolUse = @(New-Entry 'old2') }
        Write-Json $script:settings @{ hooks = @{ PreToolUse = @(New-Entry 'old'; New-Entry 'old2'; New-Entry 'foreign') } }

        Update-JsonSettingsFile -SettingsPath $script:settings -SamplePath $script:sample -HooksRecordPath $script:record -LegacyHooksPath $legacy | Out-Null

        Commands $script:settings | Should -Be @('new', 'foreign')
    }

    It 'LEGACY-RESPELT: an old repository hook respelt stays and is named in a warning' {
        $legacy = Join-Path $script:dir 'legacy.json'
        Write-Json $legacy @{ PreToolUse = @(New-Entry 'bash ~/.claude/old.sh') }
        Write-Json $script:sample @{ hooks = @{ PreToolUse = @(New-Entry 'new') } }
        Write-Json $script:settings @{ hooks = @{ PreToolUse = @(New-Entry 'bash  "~/.claude/old.sh"') } }

        Update-JsonSettingsFile -SettingsPath $script:settings -SamplePath $script:sample -HooksRecordPath $script:record -LegacyHooksPath $legacy | Out-Null

        Commands $script:settings | Should -Be @('new', 'bash  "~/.claude/old.sh"')
        @($script:warnings | Where-Object { $_ -like '*old.sh*' }).Count | Should -Be 1
    }

    It 'LEGACY-OTHER-MATCHER: an old repository hook under another matcher stays and is named in a warning' {
        $legacy = Join-Path $script:dir 'legacy.json'
        Write-Json $legacy @{ PreToolUse = @(New-Entry 'bash ~/.claude/old.sh') }
        Write-Json $script:sample @{ hooks = @{ PreToolUse = @(New-Entry 'new') } }
        Write-Json $script:settings @{ hooks = @{ PreToolUse = @(@{ matcher = 'PowerShell'; hooks = @(@{ type = 'command'; command = 'bash ~/.claude/old.sh' }) }) } }

        Update-JsonSettingsFile -SettingsPath $script:settings -SamplePath $script:sample -HooksRecordPath $script:record -LegacyHooksPath $legacy | Out-Null

        Commands $script:settings | Should -Be @('new', 'bash ~/.claude/old.sh')
        @($script:warnings | Where-Object { $_ -like '*old.sh*' }).Count | Should -Be 1
    }

    It 'NEAR-COPY: a kept hook that differs from a sample hook only in spacing, quotes or slashes is named in a warning' {
        Write-Json $script:sample @{ hooks = @{ PreToolUse = @(New-Entry 'bash ~/.claude/x.sh') } }
        Write-Json $script:settings @{ hooks = @{ PreToolUse = @(New-Entry 'bash  "~/.claude/x.sh"'; New-Entry 'unrelated') } }

        Update-JsonSettingsFile -SettingsPath $script:settings -SamplePath $script:sample -HooksRecordPath $script:record | Out-Null

        @($script:warnings | Where-Object { $_ -like '*bash  "~/.claude/x.sh"*' }).Count | Should -Be 1
        @($script:warnings | Where-Object { $_ -like '*unrelated*' }).Count | Should -Be 0
    }

    It 'NO-HOOKS-IN-SAMPLE: a sample with no hooks key neither fails nor touches the settings hooks' {
        Write-Json $script:sample @{ model = 'm' }
        Write-Json $script:settings @{ hooks = @{ PreToolUse = @(New-Entry 'foreign') } }

        { Update-JsonSettingsFile -SettingsPath $script:settings -SamplePath $script:sample -HooksRecordPath $script:record } | Should -Not -Throw

        Commands $script:settings | Should -Be @('foreign')
    }

    It '記録の場所を渡さない呼び出しは、これまでどおり hooks をまるごと置き換え、記録を作らない' {
        Write-Json $script:sample @{ hooks = @{ PreToolUse = @(New-Entry 'mine') } }
        Write-Json $script:settings @{ hooks = @{ PreToolUse = @(New-Entry 'foreign') } }

        Update-JsonSettingsFile -SettingsPath $script:settings -SamplePath $script:sample | Out-Null

        Commands $script:settings | Should -Be @('mine')
        Test-Path -LiteralPath $script:record | Should -BeFalse
    }
}
