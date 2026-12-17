param(
    [Parameter(Mandatory)] [ValidatePattern('\A[A-Za-z0-9_-]+/[A-Za-z0-9_.-]+\z')] [string] $Repository,
    [Parameter(Mandatory)] [ValidatePattern('\A[1-9][0-9]*\z')] [string] $RunId,
    [ValidatePattern('\A([0-9a-f]{40})?\z')] [string] $ExpectedTagOid = '',
    [switch] $VerifyOnly
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$api = "repos/$Repository"
$run = gh api "$api/actions/runs/$RunId" | ConvertFrom-Json
$workflow = gh api "$api/actions/workflows/package-release.yml" --jq '.id'
$tag = $run.head_branch
if ($run.event -cne 'push' -or $run.head_repository.full_name -cne $Repository -or
    $run.workflow_id.ToString() -cne $workflow -or $run.head_sha -cnotmatch '\A[0-9a-f]{40}\z' -or
    $tag -cnotmatch '\Av(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-rc\.[1-9][0-9]*)?\z') {
    throw '运行 ID 不是本仓打包工作流的正式或预发行标签构建。'
}
$prerelease = $tag.Contains('-rc.')
$success = @(gh api --paginate "$api/actions/runs/$RunId/jobs?per_page=100" --jq '.jobs[] | select(.conclusion == "success") | .name')
foreach ($job in '核对发行标签与已锁定提交', '打包 windows x86_64', '打包 linux x86_64') {
    if ($job -cnotin $success) { throw "运行 $RunId 缺少已成功的任务：$job" }
}

function Get-TagRef {
    $ref = gh api "$api/git/ref/tags/$tag" | ConvertFrom-Json
    if ($ref.ref -cne "refs/tags/$tag" -or $ref.object.type -cne 'tag' -or
        $ref.object.sha -cnotmatch '\A[0-9a-f]{40}\z' -or ($ExpectedTagOid -and $ref.object.sha -cne $ExpectedTagOid)) {
        throw '远端附注标签已变动或无法核对，不发布。'
    }
    return $ref.object.sha
}
$ExpectedTagOid = Get-TagRef
$annotated = gh api "$api/git/tags/$ExpectedTagOid" | ConvertFrom-Json
$target = $annotated.object
for ($depth = 0; $depth -lt 7 -and $target.type -ceq 'tag'; $depth++) {
    if ($target.sha -cnotmatch '\A[0-9a-f]{40}\z') { throw '附注标签引用无效。' }
    $target = (gh api "$api/git/tags/$($target.sha)" | ConvertFrom-Json).object
}
if ($target.type -cne 'commit' -or $target.sha -cne $run.head_sha) { throw '远端标签与制品构建提交不同。' }

function Get-Sha256([string] $Path) { (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant() }
function Normalize-Notes([string] $Text) { $Text.Replace("`r`n", "`n").TrimEnd("`n") }

$scratch = (New-Item -ItemType Directory -Path (Join-Path ([IO.Path]::GetTempPath()) ('gsm-github-release-' + [guid]::NewGuid()))).FullName
try {
    gh run download $RunId --repo $Repository --name release-notes --dir $scratch
    $notes = Normalize-Notes (Get-Content -LiteralPath (Join-Path $scratch 'RELEASE-NOTES.md') -Raw)
    $tagNotes = Normalize-Notes ($annotated.message -creplace '(?ms)^-----BEGIN .*?SIGNATURE-----.*\z', '')
    if ($notes -cne $tagNotes -or $notes -cnotmatch '(?m)^## 本次更新$' -or $notes -cnotmatch '(?m)^## 如何更新$') {
        throw '原构建的发行说明与标签附注不同，或缺少必须的小节。'
    }

    $uploads = [ordered] @{}
    $hashes = @{}
    function Register-Asset([string] $File, [string] $ExpectedSha = '') {
        $item = Get-Item -LiteralPath $File
        if ($item.PSIsContainer -or $item.LinkType -or $item.Length -le 0 -or $uploads.Contains($item.Name)) {
            throw "制品缺失、无效或重名：$File"
        }
        $hash = Get-Sha256 $File
        if ($ExpectedSha -and $ExpectedSha -cne $hash) { throw "制品与原清单 SHA-256 不同：$($item.Name)" }
        $uploads[$item.Name] = $item
        $hashes[$item.Name] = $hash
    }

    foreach ($platform in 'windows', 'linux') {
        $suffix = "$platform-x86_64"
        $dir = Join-Path $scratch $suffix
        $ext = if ($platform -ceq 'windows') { 'zip' } else { 'tar.gz' }
        gh run download $RunId --repo $Repository --name $suffix --dir $dir
        $inventory = Get-Content -LiteralPath (Join-Path $dir 'inventory.json') -Raw | ConvertFrom-Json
        if ($inventory.platform -cne $platform -or $inventory.arch -cne 'x86_64' -or
            $inventory.suiteSha256 -cnotmatch '\A[0-9a-f]{64}\z' -or @($inventory.plugins).Count -lt 1) {
            throw "$suffix 原制品清单无效。"
        }
        Register-Asset (Join-Path $dir "gsmanager-$suffix.zip") $inventory.suiteSha256
        $pluginFiles = @('LICENSE-GSM-agent.txt', 'SOURCE.txt')
        foreach ($plugin in $inventory.plugins) {
            if ($plugin.id -cnotmatch '\A[A-Za-z0-9][A-Za-z0-9._-]*\z' -or $plugin.version -cnotmatch '\A[0-9][A-Za-z0-9.+-]*\z' -or
                $plugin.sha256 -cnotmatch '\A[0-9a-f]{64}\z') { throw "$suffix 插件清单无效。" }
            $file = "gsm-plugin-$($plugin.id)-$($plugin.version.Replace('+','-'))-$suffix.$ext"
            if ($plugin.file -cne "plugins/$file") { throw "$suffix 插件路径与清单约定不符。" }
            $pluginFiles += $file
            Register-Asset (Join-Path $dir $plugin.file) $plugin.sha256
        }
        if (Compare-Object -CaseSensitive $pluginFiles @((Get-ChildItem -Force -LiteralPath (Join-Path $dir 'plugins')).Name)) {
            throw "$suffix 独立插件目录与清单不一致。"
        }
        # 无 layoutVersion 的历史构建保持原补发规则；新布局还必须核对嵌入组合原件。
        if ($null -ne $inventory.layoutVersion) {
            if ($inventory.layoutVersion -ne 2) { throw "$suffix 分发套件布局版本不受支持。" }
            $suitePath = Join-Path $dir "gsmanager-$suffix.zip"
            $listing = @(zipinfo -l $suitePath)
            function Is-StoredEntry([string] $Name) {
                $pattern = '^-[^\r\n]*\sstor\s+\S+\s+\S+\s+' + [regex]::Escape($Name) + '$'
                @($listing | Where-Object { $_ -cmatch $pattern }).Count -eq 1
            }
            $mainPath = "gsmanager-$suffix.$ext"
            $comboPath = 'web-upgrade/file-components-linux-x86_64.tar.gz'
            $suite = [IO.Compression.ZipFile]::OpenRead($suitePath)
            try {
                $inner = @($suite.Entries | Where-Object { $_.FullName -ceq $mainPath })
                $embedded = @($suite.Entries | Where-Object { $_.FullName -ceq $comboPath })
                if ($inner.Count -ne 1 -or $inner[0].Length -le 0 -or -not (Is-StoredEntry $mainPath) -or
                    ($platform -eq 'linux' -and $embedded.Count -ne 1) -or ($platform -eq 'windows' -and $embedded.Count -ne 0)) {
                    throw "$suffix 缺少未压缩的签名内包，或 Linux 文件组合条目与平台不符。"
                }
                if ($platform -eq 'linux') {
                    $files = @($inventory.plugins | Where-Object { $_.id -ceq 'file.manager' })
                    if ($files.Count -ne 1 -or -not (Is-StoredEntry $comboPath)) { throw 'Linux 文件组合清单不符。' }
                    $stream = $embedded[0].Open()
                    try {
                        $actual = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($stream)).ToLowerInvariant()
                        if ($files[0].sha256 -cne $actual) { throw 'Linux 文件组合与同批已签名独立包摘要不同。' }
                    } finally { $stream.Dispose() }
                }
            } finally { $suite.Dispose() }
        }
        foreach ($name in 'LICENSE-GSM-agent.txt', 'SOURCE.txt') {
            $file = Join-Path $dir "plugins/$name"
            if ($uploads.Contains($name)) {
                # 同一许可文本在 Windows 检出时可能使用 CRLF，不改动归档内的原字节。
                if ((Normalize-Notes (Get-Content -LiteralPath $file -Raw)) -cne
                    (Normalize-Notes (Get-Content -LiteralPath $uploads[$name].FullName -Raw))) {
                    throw "双平台的 $name 内容不一致。"
                }
            } else { Register-Asset $file }
        }
    }

    $sums = Join-Path $scratch 'SHA256SUMS.txt'
    $checksums = ($uploads.Keys | Sort-Object | ForEach-Object { "$($hashes[$_])  $_" }) -join "`n"
    [IO.File]::WriteAllText($sums, "$checksums`n")
    Register-Asset $sums
    Write-Output "已核对 $tag（运行 $RunId）的 $($uploads.Count) 个附件，锁定提交 $($run.head_sha)。"
    if ($VerifyOnly) { return }

    # 旧标签附注可能原本为 RainS3 撰写；只替换下载位置，保留原来的版本与升级说明。
    $notes = $notes -creplace '\[当前发布索引\]\(https://public-files\.cn-nb1\.rains3\.com/[^\s)]+/latest/release\.json\)', '本页附件' `
        -creplace '核对索引中的版本及 SHA-256', '核对本页版本及 `SHA256SUMS.txt`' `
        -creplace 'RainS3 只保留当前套件。', '本页附件与当前标签绑定。' `
        -creplace '首发没有上一正式版可从 RainS3 下载。', '首发没有上一正式版。'
    $body = "$notes`n`n## 下载与校验`n`n从本页附件下载对应平台的完整离线套件或独立插件，并按 ``SHA256SUMS.txt`` 核对 SHA-256。私有仓库需要读取权限。附件不含源码归档。`n"
    $notesFile = Join-Path $scratch 'github-notes.md'
    [IO.File]::WriteAllText($notesFile, $body)

    $ids = @(gh api --paginate "$api/releases?per_page=100" --jq ".[] | select(.tag_name == `"$tag`") | .id")
    if ($ids.Count -eq 0) {
        $null = Get-TagRef
        # 新草稿可能还未出现在列表中；直接使用创建响应中的 ID。
        $ids = @(gh api -X POST "$api/releases" -f "tag_name=$tag" -f "name=$tag" -f "target_commitish=$($run.head_sha)" `
            -F "body=@$notesFile" -F draft=true -F "prerelease=$($prerelease.ToString().ToLowerInvariant())" --jq '.id')
    }
    if ($ids.Count -ne 1 -or $ids[0] -notmatch '\A[1-9][0-9]*\z') { throw '无法唯一核对 GitHub Release。' }
    $releaseApi = "$api/releases/$($ids[0])"
    $release = gh api $releaseApi | ConvertFrom-Json
    if ($release.tag_name -cne $tag -or $release.name -cne $tag -or $release.prerelease -ne $prerelease -or
        (Normalize-Notes $release.body) -cne (Normalize-Notes $body)) { throw '同标签已有不同的说明或发布状态，不覆盖。' }
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    function Confirm-Assets($Assets) {
        $seen.Clear()
        foreach ($asset in $Assets) {
            if (-not $seen.Add($asset.name) -or -not $uploads.Contains($asset.name) -or $asset.state -cne 'uploaded' -or
                $asset.size -ne $uploads[$asset.name].Length -or $asset.digest -cne "sha256:$($hashes[$asset.name])") {
                throw "Release 附件与原制品不同或上传未完成：$($asset.name)；不覆盖。"
            }
        }
    }
    Confirm-Assets $release.assets
    if ($release.draft) {
        $missing = @($uploads.Keys | Where-Object { -not $seen.Contains($_) } | ForEach-Object { $uploads[$_].FullName })
        if ($missing.Count) { gh release upload $tag --repo $Repository @missing }
        Confirm-Assets (gh api $releaseApi | ConvertFrom-Json).assets
        if ($seen.Count -ne $uploads.Count) { throw '附件不完整，保留草稿供恢复。' }
        $null = Get-TagRef
        $latest = if ($prerelease) { 'false' } else { 'legacy' }
        gh api -X PATCH $releaseApi -F draft=false -f "make_latest=$latest" --jq '.html_url'
    }
    $release = gh api $releaseApi | ConvertFrom-Json
    Confirm-Assets $release.assets
    if ($release.draft -or $seen.Count -ne $uploads.Count) { throw 'GitHub Release 未完整发布。' }
    Write-Output "已核对 GitHub Release：$($release.html_url)"
} finally {
    Remove-Item -LiteralPath $scratch -Recurse -Force
}
