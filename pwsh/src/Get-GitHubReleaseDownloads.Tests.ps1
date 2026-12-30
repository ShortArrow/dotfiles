BeforeAll {
    . $PSScriptRoot/Get-GitHubReleaseDownloads.ps1 -Repository 'dummy/dummy'

    $script:releases = @(
        [pscustomobject]@{
            tag_name = 'v1.0.0'
            assets   = @(
                [pscustomobject]@{ name = 'app-windows.zip'; download_count = 10 }
                [pscustomobject]@{ name = 'app-linux.tar.gz'; download_count = 5 }
            )
        }
        [pscustomobject]@{
            tag_name = 'v0.9.0'
            assets   = @(
                [pscustomobject]@{ name = 'app-windows.zip'; download_count = 3 }
            )
        }
        [pscustomobject]@{
            tag_name = 'v0.8.0'
            assets   = @()
        }
    )
}

Describe 'ConvertTo-DownloadReport' {
    It 'リリース毎に asset の行と小計行を出力する' {
        $report = ConvertTo-DownloadReport -Releases $script:releases

        $v1 = $report | Where-Object Release -EQ 'v1.0.0'
        $v1.Count | Should -Be 3
        ($v1 | Where-Object Asset -EQ 'app-windows.zip').Downloads | Should -Be 10
        ($v1 | Where-Object Asset -EQ '(release total)').Downloads | Should -Be 15
    }

    It 'asset の無いリリースは小計 0 の行のみになる' {
        $report = ConvertTo-DownloadReport -Releases $script:releases

        $v08 = @($report | Where-Object Release -EQ 'v0.8.0')
        $v08.Count | Should -Be 1
        $v08[0].Asset | Should -Be '(release total)'
        $v08[0].Downloads | Should -Be 0
    }
}

Describe 'Get-GitHubReleases' {
    BeforeAll {
        function New-ReleaseBatch([int]$Count) {
            1..$Count | ForEach-Object { [pscustomobject]@{ tag_name = "v$_"; assets = @() } }
        }
    }

    BeforeEach {
        $script:savedToken = $env:GITHUB_TOKEN
        $env:GITHUB_TOKEN = $null
    }

    AfterEach {
        $env:GITHUB_TOKEN = $script:savedToken
    }

    It 'タグを指定すると、そのタグのリリースだけを 1 回の呼び出しで取る' {
        Mock Invoke-RestMethod { [pscustomobject]@{ tag_name = 'v1.2.3'; assets = @() } }

        $result = @(Get-GitHubReleases -Repository 'owner/repo' -Tag 'v1.2.3')

        $result.Count | Should -Be 1
        $result[0].tag_name | Should -Be 'v1.2.3'
        Should -Invoke Invoke-RestMethod -Times 1 -Exactly -ParameterFilter {
            $Uri -ceq 'https://api.github.com/repos/owner/repo/releases/tags/v1.2.3'
        }
    }

    It 'タグが無ければ 1 ページ 100 件で、100 件に満たないページが来るまでたどって全部返す' {
        Mock Invoke-RestMethod { New-ReleaseBatch 100 } -ParameterFilter { $Uri -like '*page=1' }
        Mock Invoke-RestMethod { New-ReleaseBatch 3 } -ParameterFilter { $Uri -like '*page=2' }

        $result = @(Get-GitHubReleases -Repository 'owner/repo')

        $result.Count | Should -Be 103
        Should -Invoke Invoke-RestMethod -Times 1 -Exactly -ParameterFilter {
            $Uri -ceq 'https://api.github.com/repos/owner/repo/releases?per_page=100&page=1'
        }
        Should -Invoke Invoke-RestMethod -Times 1 -Exactly -ParameterFilter {
            $Uri -ceq 'https://api.github.com/repos/owner/repo/releases?per_page=100&page=2'
        }
    }

    It 'ちょうど 100 件のページの次は空のページを確かめてから終わる' {
        Mock Invoke-RestMethod { New-ReleaseBatch 100 } -ParameterFilter { $Uri -like '*page=1' }
        Mock Invoke-RestMethod { @() } -ParameterFilter { $Uri -like '*page=2' }

        $result = @(Get-GitHubReleases -Repository 'owner/repo')

        $result.Count | Should -Be 100
        Should -Invoke Invoke-RestMethod -Times 2 -Exactly
    }

    It 'GITHUB_TOKEN があれば Bearer 認証を付け、無ければ認証ヘッダーを付けない' {
        Mock Invoke-RestMethod { [pscustomobject]@{ tag_name = 'v1'; assets = @() } }

        Get-GitHubReleases -Repository 'owner/repo' -Tag 'v1' | Out-Null
        Should -Invoke Invoke-RestMethod -Times 1 -Exactly -ParameterFilter { -not $Headers.ContainsKey('Authorization') }

        $env:GITHUB_TOKEN = 'secret-token'
        Get-GitHubReleases -Repository 'owner/repo' -Tag 'v1' | Out-Null
        Should -Invoke Invoke-RestMethod -Times 1 -Exactly -ParameterFilter { $Headers.Authorization -ceq 'Bearer secret-token' }
    }

    It 'GitHub API の JSON 形式を Accept に指定する' {
        Mock Invoke-RestMethod { [pscustomobject]@{ tag_name = 'v1'; assets = @() } }

        Get-GitHubReleases -Repository 'owner/repo' -Tag 'v1' | Out-Null

        Should -Invoke Invoke-RestMethod -Times 1 -Exactly -ParameterFilter { $Headers.Accept -ceq 'application/vnd.github+json' }
    }
}

Describe 'Measure-TotalDownloads' {
    It '全リリースの合計を返す' {
        Measure-TotalDownloads -Releases $script:releases | Should -Be 18
    }

    It '空のリリース一覧では 0 を返す' {
        Measure-TotalDownloads -Releases @() | Should -Be 0
    }
}
