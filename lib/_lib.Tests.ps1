BeforeAll {
    . $PSScriptRoot/_lib.ps1

    # Write-Registry <text> [-Bom]: a dotfm.toml in TestDrive, LF line ends.
    function Write-Registry([string]$Text, [switch]$Bom) {
        $path = Join-Path $TestDrive "$([guid]::NewGuid()).toml"
        [IO.File]::WriteAllText($path, $Text, [Text.UTF8Encoding]::new([bool]$Bom))
        $path
    }
}

Describe 'Read-DotfileRegistry' {
    It 'declares a tool whose header is followed at once by a comment' {
        $path = Write-Registry "[tools.foo]#c`n"

        (Read-DotfileRegistry $path).Keys | Should -Contain 'foo'
    }

    It 'declares a tool whose header is the first line after a byte order mark' {
        $path = Write-Registry "[tools.foo]`n" -Bom

        (Read-DotfileRegistry $path).Keys | Should -Contain 'foo'
    }

    It 'does not declare a tool named only in a comment or a value' {
        $path = Write-Registry "# [tools.gone]`n#[[tools.gone.links]]`n[tools.other]`nnote = `"[tools.gone] # [[tools.gone.links]]`"`n"

        (Read-DotfileRegistry $path).Keys | Should -Not -Contain 'gone'
    }

    It 'keeps a # inside a quoted value' {
        $path = Write-Registry "[[tools.foo.links]]`nsrc = `"foo/a #b`"  # trailing`ndst.linux = `"`$HOME/x`"`n"

        (Read-DotfileRegistry $path)['foo'].links[0].src | Should -Be 'foo/a #b'
    }

    It 'keeps a # that follows an escaped quote inside a quoted value' {
        $path = Write-Registry "[[tools.foo.links]]`nsrc = `"foo/a\`"b#c`"  # trailing`ndst.linux = `"`$HOME/x`"`n"

        (Read-DotfileRegistry $path)['foo'].links[0].src | Should -Be 'foo/a\"b#c'
    }

    It 'reads a single-quoted platform name that holds a #' {
        $path = Write-Registry "[tools.foo]`nplatforms = ['w#x', `"linux`"]  # trailing`n"

        (Read-DotfileRegistry $path)['foo'].platforms | Should -Be 'w#x', 'linux'
    }
}

Describe 'Remove-TomlComment' {
    It 'reads <Line> as <Want>, as dotfile_registry_lines in _lib.sh does' -TestCases @(
        @{ Line = 'a = ''x"y#z''  # d'; Want = 'a = ''x"y#z''  ' }
        @{ Line = 'b = "it''s #1"  # d'; Want = 'b = "it''s #1"  ' }
    ) {
        Remove-TomlComment $Line | Should -Be $Want
    }
}
