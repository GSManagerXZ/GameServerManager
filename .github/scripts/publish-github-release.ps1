param(
    [Parameter(Mandatory)] [ValidatePattern('\A[A-Za-z0-9_-]+/[A-Za-z0-9_.-]+\z')] [string] $Repository,
    [Parameter(Mandatory)] [ValidatePattern('\A[1-9][0-9]*\z')] [string] $RunId,
    [ValidatePattern('\A([1-9][0-9]*)?\z')] [string] $ReleaseId = '',
    [ValidatePattern('\A(v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-rc\.[1-9][0-9]*)?)?\z')] [string] $Tag = '',
    [ValidatePattern('\A([0-9a-f]{40})?\z')] [string] $TagObject = '',
    [ValidatePattern('\A([0-9a-f]{40})?\z')] [string] $Commit = '',
    [ValidatePattern('\A([0-9a-f]{40})?\z')] [string] $Agent = '',
    [ValidatePattern('\A([0-9a-f]{40})?\z')] [string] $Panel = '',
    [string] $PluginManifest = '',
    [string] $ArtifactsDirectory = '',
    [switch] $Backfill,
    [switch] $VerifyOnly,
    [string] $UploadBase = 'https://uploads.github.com'
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$script:GhCommand = if ($env:GSM_GH_COMMAND) { $env:GSM_GH_COMMAND } else { 'gh' }
$tagPattern = '\Av(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-rc\.[1-9][0-9]*)?\z'
$shaPattern = '\A[0-9a-f]{40}\z'
$sha256Pattern = '\A[0-9a-f]{64}\z'

function Fail([string] $Message) { throw "发布 GitHub 附件失败：$Message" }

function Get-Sha256([string] $Path) {
    (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Invoke-Gh {
    param([Parameter(Mandatory)] [string[]] $Arguments)
    $global:LASTEXITCODE = 0
    $output = & $script:GhCommand @Arguments
    if ($LASTEXITCODE -ne 0) {
        Fail "调用 GitHub CLI 失败（gh $($Arguments -join ' ')）；请核对令牌权限、网络与参数后重试。"
    }
    return ((@($output) | ForEach-Object { [string]$_ }) -join "`n")
}

function Invoke-GhJson {
    param([Parameter(Mandatory)] [string[]] $Arguments)
    $text = Invoke-Gh $Arguments
    try { return ($text | ConvertFrom-Json) }
    catch { Fail "GitHub CLI 返回了无法解析的 JSON（gh $($Arguments -join ' ')）。" }
}

function Get-ReleaseById([string] $Id) {
    if ($Id -cnotmatch '\A[1-9][0-9]*\z') { Fail '缺少有效的 GitHub Release ID。' }
    return Invoke-GhJson @('api', "repos/$Repository/releases/$Id")
}

function Get-ReleaseByTag([string] $Name) {
    try { return Invoke-GhJson @('api', "repos/$Repository/releases/tags/$Name") }
    catch { Fail "找不到标签 $Name 已发布的原 Release；请先创建并发布 Release，本脚本不创建或改写正文。" }
}

# 只核对身份、状态和附件；不读取或比较 release.body，也不读取标签附注。
function Assert-Release($Release, [string] $ExpectedId, [string] $ExpectedTag, [bool] $IsStable) {
    if ($null -eq $Release) { Fail '无法读取原 GitHub Release。' }
    if ([string]$Release.id -cne $ExpectedId) { Fail "GitHub Release $ExpectedId 不存在或 ID 不符；不处理其他 Release。" }
    if ($Release.tag_name -cne $ExpectedTag) { Fail "GitHub Release $ExpectedId 的标签与本次发布标签 $ExpectedTag 不一致。" }
    if ($Release.draft -ne $false) { Fail "GitHub Release $ExpectedId 仍是草稿；不自动发布草稿。" }
    if ($Release.prerelease -isnot [bool]) { Fail 'GitHub Release 的预发行状态无法识别。' }
    if (-not $IsStable -and $Release.prerelease -ne $true) {
        Fail "RC 标签 $ExpectedTag 的 GitHub Release 必须保持预发行状态。"
    }
}

function Assert-Tag([string] $Name, [string] $ExpectedObject, [string] $ExpectedCommit) {
    $ref = Invoke-GhJson @('api', "repos/$Repository/git/ref/tags/$Name")
    if ($ref.ref -cne "refs/tags/$Name") { Fail "远端标签引用与 $Name 不一致；停止发布。" }
    $object = $ref.object
    if ($null -eq $object -or $object.sha -cnotmatch $shaPattern) { Fail '远端标签引用无效；停止发布。' }
    if ($ExpectedObject -and $object.sha -cne $ExpectedObject) {
        Fail "远端标签 $Name 的引用已变化；停止发布。"
    }
    $top = [string]$object.sha
    for ($depth = 0; $depth -lt 8 -and $object.type -ceq 'tag'; $depth++) {
        $tagObject = Invoke-GhJson @('api', "repos/$Repository/git/tags/$($object.sha)")
        if ($depth -eq 0 -and $tagObject.tag -cne $Name) { Fail '远端附注标签的名称与发布标签不一致；停止发布。' }
        $object = $tagObject.object
        if ($null -eq $object -or $object.sha -cnotmatch $shaPattern) { Fail '远端标签对象无效；停止发布。' }
    }
    if ($null -eq $object -or $object.type -cne 'commit') { Fail '远端标签没有指向提交（仅接受提交或附注标签）；停止发布。' }
    if ($ExpectedCommit -and $object.sha -cne $ExpectedCommit) {
        Fail "远端标签 $Name 解析出的提交与目标提交不一致；停止发布。"
    }
    return $top
}

function Get-ComponentsFromCommit([string] $TargetCommit) {
    $commitObject = Invoke-GhJson @('api', "repos/$Repository/git/commits/$TargetCommit")
    $treeSha = [string]$commitObject.tree.sha
    if ($treeSha -cnotmatch $shaPattern) { Fail '无法读取目标提交的树对象。' }
    $tree = Invoke-GhJson @('api', "repos/$Repository/git/trees/$treeSha")
    if ($tree.truncated -eq $true) { Fail '目标提交的树对象被截断，无法核对锁定组件。' }
    $found = @{}
    foreach ($entry in @($tree.tree)) {
        if ($entry.path -cin @('GSM-agent', 'GSM-panel')) {
            if ($entry.mode -cne '160000' -or $entry.type -cne 'commit' -or $entry.sha -cnotmatch $shaPattern) {
                Fail "目标提交的 $($entry.path) 不是有效的组件锁定指针。"
            }
            $found[[string]$entry.path] = [string]$entry.sha
        }
    }
    if (-not $found.ContainsKey('GSM-agent') -or -not $found.ContainsKey('GSM-panel')) {
        Fail '目标提交没有同时锁定 GSM-agent 与 GSM-panel。'
    }
    return @{ Agent = $found['GSM-agent']; Panel = $found['GSM-panel'] }
}

function Get-PluginManifest([string] $AgentCommit) {
    if ($PluginManifest) {
        $manifestPath = [IO.Path]::GetFullPath($PluginManifest)
        if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
            Fail "找不到锁定的 Agent 构建清单 $PluginManifest；请检查检出步骤。"
        }
        $text = Get-Content -LiteralPath $manifestPath -Raw -Encoding utf8
    } else {
        $text = Invoke-Gh @('api', "repos/GSManagerXZ/GSM-agent/contents/plugins/build-manifest.json?ref=$AgentCommit", '-H', 'Accept: application/vnd.github.raw+json')
    }
    $manifest = $null
    try { $manifest = $text | ConvertFrom-Json }
    catch { Fail 'Agent 构建清单不是有效 JSON。' }
    if (@($manifest.plugins).Count -lt 1) { Fail '锁定的 Agent 构建清单没有插件。' }
    return $manifest
}

function Get-ArtifactRoot([string] $WorkRoot) {
    if ($ArtifactsDirectory) {
        $root = [IO.Path]::GetFullPath($ArtifactsDirectory)
        if (-not (Test-Path -LiteralPath $root -PathType Container)) {
            Fail "制品目录 $ArtifactsDirectory 不存在；请检查下载步骤。"
        }
        return $root
    }
    $root = Join-Path $WorkRoot 'artifacts'
    $null = New-Item -ItemType Directory -Path $root
    foreach ($platform in 'windows', 'linux') {
        $suffix = "$platform-x86_64"
        $dir = Join-Path $root $suffix
        $null = New-Item -ItemType Directory -Path $dir
        $null = Invoke-Gh @('run', 'download', $RunId, '--repo', $Repository, '--name', $suffix, '--dir', $dir)
    }
    return $root
}

function Assert-SuiteLayout([string] $SuitePath, [string] $Platform, [string] $Extension, [object[]] $Plugins) {
    $innerName = "gsmanager-$Platform-x86_64.$Extension"
    $comboName = 'web-upgrade/file-components-linux-x86_64.tar.gz'
    $suite = [IO.Compression.ZipFile]::OpenRead($SuitePath)
    try {
        $inner = @($suite.Entries | Where-Object { $_.FullName -ceq $innerName })
        $embedded = @($suite.Entries | Where-Object { $_.FullName -ceq $comboName })
        if ($inner.Count -ne 1 -or $inner[0].Length -le 0 -or $inner[0].CompressedLength -ne $inner[0].Length) {
            Fail "$Platform 套件缺少未压缩的签名内包 $innerName。"
        }
        if ($Platform -eq 'linux') {
            $files = @($Plugins | Where-Object { $_.id -ceq 'file.manager' })
            if ($files.Count -ne 1 -or $embedded.Count -ne 1 -or $embedded[0].CompressedLength -ne $embedded[0].Length) {
                Fail 'Linux 套件的文件组合条目或清单不符。'
            }
            $stream = $embedded[0].Open()
            try { $actual = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($stream)).ToLowerInvariant() }
            finally { $stream.Dispose() }
            if ($actual -cne $files[0].sha256) { Fail 'Linux 文件组合与同批已签名独立包摘要不同。' }
        } elseif ($embedded.Count -ne 0) {
            Fail 'Windows 套件不应包含 Linux 文件组合。'
        }
    } finally { $suite.Dispose() }
}

function Get-ExpectedAssets([string] $Root, $Manifest, [string] $AgentCommit, [string] $PanelCommit, [string] $WorkRoot) {
    $expected = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
    $common = @{}
    $catalog = @($Manifest.plugins)
    foreach ($platform in 'windows', 'linux') {
        $suffix = "$platform-x86_64"
        $extension = if ($platform -ceq 'windows') { 'zip' } else { 'tar.gz' }
        $dir = Join-Path $Root $suffix
        if (-not (Test-Path -LiteralPath $dir -PathType Container)) { Fail "缺少 $suffix 制品目录。" }
        $inventoryPath = Join-Path $dir 'inventory.json'
        if (-not (Test-Path -LiteralPath $inventoryPath -PathType Leaf)) { Fail "缺少 $suffix 的 inventory.json。" }
        $inventory = $null
        try { $inventory = Get-Content -LiteralPath $inventoryPath -Raw -Encoding utf8 | ConvertFrom-Json }
        catch { Fail "$suffix 的 inventory.json 不是有效 JSON。" }
        if ($inventory.platform -cne $platform -or $inventory.arch -cne 'x86_64') {
            Fail "$suffix 的 inventory.json 平台或架构不符。"
        }
        if ($null -ne $inventory.layoutVersion -and [int]$inventory.layoutVersion -ne 2) {
            Fail "$suffix 的 inventory.json 布局版本不受支持。"
        }
        if ([string]$inventory.suiteSha256 -cnotmatch $sha256Pattern) { Fail "$suffix 的套件摘要无效。" }
        $plugins = @($inventory.plugins)
        if ($plugins.Count -lt 1) { Fail "$suffix 的插件清单为空。" }

        $suiteName = "gsmanager-$suffix.zip"
        $suitePath = Join-Path $dir $suiteName
        if (-not (Test-Path -LiteralPath $suitePath -PathType Leaf)) { Fail "缺少 $suffix 的完整套件。" }
        $suiteSha = Get-Sha256 $suitePath
        if ($suiteSha -cne $inventory.suiteSha256) { Fail "$suffix 套件 SHA-256 与 inventory.json 不一致。" }
        $expected[$suiteName] = @{ Path = $suitePath; Bytes = [long](Get-Item -LiteralPath $suitePath).Length; Sha256 = $suiteSha }

        $pluginNames = @()
        $seenIds = @{}
        $seenNames = @{}
        foreach ($plugin in $plugins) {
            if ($null -eq $plugin -or $plugin.id -isnot [string] -or $plugin.id -cnotmatch '\A[A-Za-z0-9][A-Za-z0-9._-]*\z') {
                Fail "$suffix 的插件 ID 无效。"
            }
            if ($plugin.version -isnot [string] -or $plugin.version -cnotmatch '\A[0-9][A-Za-z0-9.+-]*\z') {
                Fail "$suffix 插件 $($plugin.id) 的版本无效。"
            }
            if ($plugin.sha256 -isnot [string] -or $plugin.sha256 -cnotmatch $sha256Pattern) {
                Fail "$suffix 插件 $($plugin.id) 的 SHA-256 无效。"
            }
            if ($seenIds.ContainsKey($plugin.id)) { Fail "$suffix 的插件清单重复登记 $($plugin.id)。" }
            $seenIds[$plugin.id] = $true
            $artifactName = "gsm-plugin-$($plugin.id)-$($plugin.version.Replace('+', '-'))-$suffix.$extension"
            if ($plugin.file -cne "plugins/$artifactName") { Fail "$suffix 插件 $($plugin.id) 的路径与约定不符。" }
            if ($seenNames.ContainsKey($artifactName)) { Fail "$suffix 的插件附件名重复：$artifactName。" }
            $seenNames[$artifactName] = $true
            $pluginPath = Join-Path $dir "plugins/$artifactName"
            if (-not (Test-Path -LiteralPath $pluginPath -PathType Leaf)) { Fail "$suffix 缺少插件 $($plugin.id) 的独立包。" }
            $pluginSha = Get-Sha256 $pluginPath
            if ($pluginSha -cne $plugin.sha256) { Fail "$suffix 插件 $($plugin.id) 的 SHA-256 与 inventory.json 不一致。" }
            $expected[$artifactName] = @{ Path = $pluginPath; Bytes = [long](Get-Item -LiteralPath $pluginPath).Length; Sha256 = $pluginSha }
            $pluginNames += $artifactName
        }

        $pluginDir = Join-Path $dir 'plugins'
        if (-not (Test-Path -LiteralPath $pluginDir -PathType Container)) { Fail "$suffix 缺少 plugins 目录。" }
        $actualNames = @(Get-ChildItem -Force -LiteralPath $pluginDir -File | ForEach-Object Name)
        $wantedNames = @(@($pluginNames) + @('LICENSE-GSM-agent.txt', 'SOURCE.txt') | Sort-Object)
        if (Compare-Object -CaseSensitive -ReferenceObject $wantedNames -DifferenceObject @($actualNames | Sort-Object)) {
            Fail "$suffix 的独立插件目录与清单不一致。"
        }

        foreach ($name in 'LICENSE-GSM-agent.txt', 'SOURCE.txt') {
            $path = Join-Path $pluginDir $name
            if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { Fail "$suffix 缺少 $name。" }
            $sha = Get-Sha256 $path
            if ($common.ContainsKey($name) -and $common[$name].Sha256 -cne $sha) {
                if ($name -cne 'LICENSE-GSM-agent.txt') { Fail "双平台的 $name 内容不一致；停止发布。" }
                # 补发旧制品时仅接受 Windows 的 CRLF 差异；Latin1 保证比较不丢失任何字节。
                $windows = [Text.Encoding]::Latin1.GetString([IO.File]::ReadAllBytes($common[$name].Path))
                $linux = [Text.Encoding]::Latin1.GetString([IO.File]::ReadAllBytes($path))
                if (-not [string]::Equals($windows.Replace("`r`n", "`n"), $linux, [StringComparison]::Ordinal)) {
                    Fail "双平台的 $name 内容不一致（不只是换行差异）；停止发布。"
                }
            }
            # 公共附件取 Linux 原件，其摘要仍按实际上传字节计算。
            $common[$name] = @{ Path = $path; Bytes = [long](Get-Item -LiteralPath $path).Length; Sha256 = $sha }
        }

        if ($null -ne $inventory.layoutVersion) {
            Assert-SuiteLayout $suitePath $platform $extension $plugins
        }

        $supported = @($catalog | Where-Object {
                $targets = if ($null -eq $_.supportedTargets) { @() } else { @($_.supportedTargets) }
                $targets.Count -eq 0 -or @($targets | Where-Object { $_.os -ceq $platform -and $_.arch -ceq 'x86_64' }).Count -gt 0
            } | ForEach-Object { "$($_.id)@$($_.version)" } | Sort-Object)
        $actual = @($plugins | ForEach-Object { "$($_.id)@$($_.version)" } | Sort-Object)
        if (($supported -join "`n") -cne ($actual -join "`n")) {
            $missing = @($supported | Where-Object { $_ -cnotin $actual })
            $extra = @($actual | Where-Object { $_ -cnotin $supported })
            Fail "$suffix 的插件清单与锁定 build-manifest.json 不一致；缺少：$($missing -join '、')；多出：$($extra -join '、')。"
        }
    }

    foreach ($name in 'LICENSE-GSM-agent.txt', 'SOURCE.txt') {
        if (-not $common.ContainsKey($name)) { Fail "双平台缺少 $name。" }
        $expected[$name] = $common[$name]
    }
    $sourcePath = $common['SOURCE.txt'].Path
    $sourceText = Get-Content -LiteralPath $sourcePath -Raw -Encoding utf8
    $urls = @($sourceText -split "`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ -cmatch '\Ahttps?://' })
    $agentUrl = "https://github.com/GSManagerXZ/GSM-agent/tree/$AgentCommit"
    $panelUrl = "https://github.com/GSManagerXZ/GSM-panel/tree/$PanelCommit"
    if (@($urls | Where-Object { $_ -ceq $agentUrl }).Count -ne 1) {
        Fail 'SOURCE.txt 的 Agent 仓库地址与锁定的组件提交不一致；停止发布。'
    }
    $panelUrls = @($urls | Where-Object { $_ -cmatch '\Ahttps://github\.com/GSManagerXZ/GSM-panel/tree/' })
    if ($panelUrls.Count -gt 1 -or ($panelUrls.Count -eq 1 -and $panelUrls[0] -cne $panelUrl)) {
        Fail 'SOURCE.txt 的 Panel 仓库地址与锁定的组件提交不一致；停止发布。'
    }
    $unknown = @($urls | Where-Object { $_ -cne $agentUrl -and $_ -cne $panelUrl })
    if ($unknown.Count -gt 0) { Fail "SOURCE.txt 含无法识别的构建地址：$($unknown -join '、')。" }

    $names = @($expected.Keys | Sort-Object)
    $sumsPath = Join-Path $WorkRoot 'SHA256SUMS.txt'
    $lines = @($names | ForEach-Object { "$($expected[$_].Sha256)  $_" })
    [IO.File]::WriteAllText($sumsPath, (($lines -join "`n") + "`n"))
    $expected['SHA256SUMS.txt'] = @{ Path = $sumsPath; Bytes = [long](Get-Item -LiteralPath $sumsPath).Length; Sha256 = Get-Sha256 $sumsPath }
    return $expected
}

function Get-ReleaseAssets($Release) {
    if ($null -eq $Release.assets) { return ,@() }
    return ,@($Release.assets)
}

function Assert-ReleaseAssets($Release, $Expected, [switch] $RequireComplete) {
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($asset in (Get-ReleaseAssets $Release)) {
        $name = [string]$asset.name
        if (-not $Expected.ContainsKey($name)) { Fail "GitHub Release 含预期之外的附件 $name；请人工核对后重跑。" }
        if (-not $seen.Add($name)) { Fail "GitHub Release 含重复附件 $name。" }
        $want = $Expected[$name]
        if ($asset.state -cne 'uploaded' -or [long]$asset.size -ne [long]$want.Bytes -or
            $asset.digest -cne "sha256:$($want.Sha256)") {
            Fail "GitHub Release 附件 $name 与同批已校验制品不同或上传未完成；不覆盖，请人工核对。"
        }
    }
    if ($RequireComplete -and $seen.Count -ne $Expected.Count) {
        $missing = @($Expected.Keys | Where-Object { -not $seen.Contains($_) } | Sort-Object)
        Fail "GitHub Release 附件不完整，缺少：$($missing -join '、')。"
    }
    return ,$seen
}

function Send-ReleaseAsset([string] $AssetName, [string] $Path, [long] $Bytes, [string] $Sha256) {
    $token = $env:GH_TOKEN
    if ([string]::IsNullOrEmpty($token)) { Fail '缺少 GH_TOKEN；无法上传 GitHub Release 附件。' }
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { Fail "待上传附件 $AssetName 缺失；请重跑本工作流。" }
    $item = Get-Item -LiteralPath $Path
    if ($item.Length -ne $Bytes -or (Get-Sha256 $Path) -cne $Sha256) {
        Fail "待上传附件 $AssetName 与已校验摘要不符；停止上传。"
    }
    $uri = [Uri]"$UploadBase/repos/$Repository/releases/$ReleaseId/assets?name=$([Uri]::EscapeDataString($AssetName))"
    $expectedOrigin = ([Uri]$UploadBase).GetLeftPart([UriPartial]::Authority)
    $loopback = $UploadBase -cmatch '\Ahttp://127\.0\.0\.1:[0-9]{1,5}\z'
    $schemeAllowed = ($uri.Scheme -ceq 'https') -or ($loopback -and $uri.Scheme -ceq 'http' -and $uri.Host -ceq '127.0.0.1')
    if (-not $schemeAllowed -or $uri.GetLeftPart([UriPartial]::Authority) -cne $expectedOrigin -or $uri.UserInfo) {
        Fail 'GitHub Release 附件上传地址不符合固定 uploads.github.com 约束；停止上传。'
    }
    $cts = [System.Threading.CancellationTokenSource]::new([TimeSpan]::FromMinutes(30))
    $stream = $null
    $content = $null
    $request = $null
    $response = $null
    try {
        $stream = [IO.File]::OpenRead($Path)
        $content = [System.Net.Http.StreamContent]::new($stream, 81920)
        $content.Headers.ContentType = [System.Net.Http.Headers.MediaTypeHeaderValue]::Parse('application/octet-stream')
        $content.Headers.ContentLength = $Bytes
        $request = [System.Net.Http.HttpRequestMessage]::new([System.Net.Http.HttpMethod]::Post, $uri)
        $request.Content = $content
        $null = $request.Headers.TryAddWithoutValidation('Authorization', "Bearer $token")
        $null = $request.Headers.TryAddWithoutValidation('Accept', 'application/vnd.github+json')
        $null = $request.Headers.TryAddWithoutValidation('X-GitHub-Api-Version', '2022-11-28')
        $null = $request.Headers.TryAddWithoutValidation('User-Agent', 'GSManager4-release-actions')
        try {
            $response = $script:UploadHttp.SendAsync($request, [System.Net.Http.HttpCompletionOption]::ResponseHeadersRead, $cts.Token).GetAwaiter().GetResult()
        } catch {
            Fail "上传 GitHub Release 附件 $AssetName 超时或网络失败；请核对 Release 附件后重跑。"
        }
        $status = [int]$response.StatusCode
        try { $body = $response.Content.ReadAsStringAsync($cts.Token).GetAwaiter().GetResult() }
        catch { Fail "读取上传 GitHub Release 附件 $AssetName 的响应失败；请核对 Release 附件后重跑。" }
        if ($status -ne 201) {
            Fail "上传 GitHub Release 附件 $AssetName 失败（HTTP $status）；请核对令牌权限、Release 状态和附件后重跑。"
        }
        $asset = $null
        try { $asset = $body | ConvertFrom-Json }
        catch { Fail "上传 $AssetName 后 GitHub 返回了无法解析的响应；请重跑本工作流。" }
        if ($asset.name -cne $AssetName -or [long]$asset.size -ne $Bytes -or $asset.state -cne 'uploaded') {
            Fail "上传 $AssetName 后 GitHub 回执与预期不符；请核对 Release 附件后重跑。"
        }
        if ($null -ne $asset.digest -and $asset.digest -cne "sha256:$Sha256") {
            Fail "上传 $AssetName 后的 GitHub 摘要与已校验制品不一致；请核对 Release 附件。"
        }
    } finally {
        if ($null -ne $response) { $response.Dispose() }
        if ($null -ne $request) { $request.Dispose() }
        if ($null -ne $content) { $content.Dispose() }
        if ($null -ne $stream) { $stream.Dispose() }
        $cts.Dispose()
    }
}

if ($UploadBase -cne 'https://uploads.github.com' -and $UploadBase -cnotmatch '\Ahttp://127\.0\.0\.1:[0-9]{1,5}\z') {
    Fail 'GitHub 附件上传地址只能是 https://uploads.github.com；测试夹具可使用本机回环地址。'
}
$UploadBase = $UploadBase.TrimEnd('/')
$uploadHandler = [System.Net.Http.HttpClientHandler]::new()
$uploadHandler.AllowAutoRedirect = $false
$uploadHandler.UseCookies = $false
$script:UploadHttp = [System.Net.Http.HttpClient]::new($uploadHandler)
$script:UploadHttp.Timeout = [System.Threading.Timeout]::InfiniteTimeSpan

$work = Join-Path ([IO.Path]::GetTempPath()) ('gsm-publish-' + [guid]::NewGuid())
$null = New-Item -ItemType Directory -Path $work
try {
    if ($Backfill) {
        $run = Invoke-GhJson @('api', "repos/$Repository/actions/runs/$RunId")
        $workflow = Invoke-GhJson @('api', "repos/$Repository/actions/workflows/package-release.yml")
        if ($run.event -cne 'push' -or $run.head_repository.full_name -cne $Repository -or
            [string]$run.workflow_id -cne [string]$workflow.id -or $run.status -cne 'completed' -or
            $run.conclusion -cne 'success' -or $run.head_sha -cnotmatch $shaPattern -or
            $run.head_branch -cnotmatch $tagPattern) {
            Fail '运行 ID 不是本仓已成功的标签打包运行。'
        }
        $Tag = [string]$run.head_branch
        $Commit = [string]$run.head_sha
        $jobs = Invoke-GhJson @('run', 'view', $RunId, '--repo', $Repository, '--json', 'jobs')
        $success = @($jobs.jobs | Where-Object { $_.conclusion -ceq 'success' } | ForEach-Object { $_.name })
        foreach ($name in '核对发行标签与已锁定提交', '打包 windows x86_64', '打包 linux x86_64') {
            if ($name -cnotin $success) { Fail "运行 $RunId 缺少已成功的任务：$name" }
        }
        $components = Get-ComponentsFromCommit $Commit
        $Agent = $components.Agent
        $Panel = $components.Panel
        $release = Get-ReleaseByTag $Tag
        $ReleaseId = [string]$release.id
        $TagObject = Assert-Tag $Tag '' $Commit
    } else {
        if ($ReleaseId -cnotmatch '\A[1-9][0-9]*\z') { Fail '缺少有效的 GitHub Release ID。' }
        if ($Tag -cnotmatch $tagPattern -or $Commit -cnotmatch $shaPattern -or $Agent -cnotmatch $shaPattern -or
            $Panel -cnotmatch $shaPattern -or $TagObject -cnotmatch $shaPattern) {
            Fail '发布预检输出不完整；请检查 inspect 作业。'
        }
        $components = Get-ComponentsFromCommit $Commit
        if ($components.Agent -cne $Agent -or $components.Panel -cne $Panel) {
            Fail '发布预检的组件提交与目标提交的锁定指针不一致；停止发布。'
        }
        $release = Get-ReleaseById $ReleaseId
        $TagObject = Assert-Tag $Tag $TagObject $Commit
    }

    $isStable = -not $Tag.Contains('-rc.')
    Assert-Release $release $ReleaseId $Tag $isStable
    $manifest = Get-PluginManifest $Agent
    $artifactRoot = Get-ArtifactRoot $work
    $expected = Get-ExpectedAssets $artifactRoot $manifest $Agent $Panel $work

    $release = Get-ReleaseById $ReleaseId
    Assert-Release $release $ReleaseId $Tag $isStable
    $seen = Assert-ReleaseAssets $release $expected
    if ($VerifyOnly) {
        Write-Output "已核对标签 $Tag（运行 $RunId）的 $($expected.Count) 个附件，锁定提交 $Commit。"
        return
    }
    $missingNames = @($expected.Keys | Where-Object { -not $seen.Contains($_) } | Sort-Object)
    if ($isStable -and $release.prerelease -eq $false) {
        if ($missingNames.Count -gt 0) {
            Fail '原 Release 在附件上传前不再是预发行状态且附件不完整；停止。'
        }
        $null = Assert-ReleaseAssets $release $expected -RequireComplete
        Write-Output "标签 $Tag 的 GitHub Release 已是正式状态且附件完整；未修改任何内容。"
        return
    }

    if ($missingNames.Count -gt 0) {
        $release = Get-ReleaseById $ReleaseId
        Assert-Release $release $ReleaseId $Tag $isStable
        if ($release.prerelease -ne $true) { Fail '原 Release 在附件上传前不再是预发行状态；停止。' }
        $null = Assert-Tag $Tag $TagObject $Commit
        foreach ($name in $missingNames) {
            $want = $expected[$name]
            Send-ReleaseAsset $name ([string]$want.Path) ([long]$want.Bytes) ([string]$want.Sha256)
        }
    }

    $release = Get-ReleaseById $ReleaseId
    Assert-Release $release $ReleaseId $Tag $isStable
    $null = Assert-ReleaseAssets $release $expected -RequireComplete
    if ($isStable -and $release.prerelease -eq $true) {
        $null = Assert-Tag $Tag $TagObject $Commit
        $null = Invoke-Gh @('api', '-X', 'PATCH', "repos/$Repository/releases/$ReleaseId", '-F', 'prerelease=false')
        $release = Get-ReleaseById $ReleaseId
        Assert-Release $release $ReleaseId $Tag $isStable
        if ($release.prerelease -ne $false) { Fail '稳定标签的 GitHub Release 转正未生效；请核对后重跑。' }
    }
    if (-not $isStable -and $release.prerelease -ne $true) {
        Fail '预发行标签的 GitHub Release 状态被改变；请人工核对。'
    }
    $null = Assert-ReleaseAssets $release $expected -RequireComplete
    $state = if ($isStable) { '已设为正式版' } else { '保持预发行' }
    Write-Output "已核对标签 $Tag（运行 $RunId，$($expected.Count) 个附件）并上传原 GitHub Release（ID $ReleaseId）；$state。"
} finally {
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}
