param(
    [Parameter(Mandatory)] [ValidatePattern('\A[A-Za-z0-9_-]+/[A-Za-z0-9_.-]+\z')] [string] $Repository,
    [Parameter(Mandatory)] [ValidatePattern('\A[1-9][0-9]*\z')] [string] $ReleaseId,
    [Parameter(Mandatory)] [ValidatePattern('\Av(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-rc\.[1-9][0-9]*)?\z')] [string] $Tag,
    [Parameter(Mandatory)] [ValidatePattern('\A[0-9a-f]{40}\z')] [string] $TagObject,
    [Parameter(Mandatory)] [ValidatePattern('\A[0-9a-f]{40}\z')] [string] $Commit,
    [Parameter(Mandatory)] [ValidatePattern('\A[0-9a-f]{40}\z')] [string] $Agent,
    [Parameter(Mandatory)] [ValidatePattern('\A[0-9a-f]{40}\z')] [string] $Panel,
    [Parameter(Mandatory)] [string] $PluginManifest,
    [Parameter(Mandatory)] [string] $OutputDirectory,
    [Parameter(Mandatory)] [string] $DockerInputDirectory,
    [ValidateRange(1, 500)] [int] $PollAttempts = 360,
    [ValidateRange(1, 600)] [int] $PollSeconds = 30,
    [ValidateRange(0, 600)] [int] $PollMinutes = 180,
    [ValidateRange(1, 120)] [int] $IndexTimeoutSeconds = 20,
    [ValidateRange(1, 3600)] [int] $DownloadTimeoutSeconds = 600,
    [ValidateRange(1, 240)] [int] $UploadTimeoutMinutes = 30,
    [ValidateRange(0, 600)] [int] $RetrySeconds = 5,
    [string] $PublicBase = 'https://public-files.cn-nb1.rains3.com/%E5%BC%80%E6%BA%90%E9%A1%B9%E7%9B%AE/GSManager4',
    [string] $UploadBase = 'https://uploads.github.com'
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false

# HPC 只写 RainS3，本脚本只读取固定公网基址下的 latest 对象；索引里的 url 只用于核对，不用于决定下载位置。
$defaultPublicBase = 'https://public-files.cn-nb1.rains3.com/%E5%BC%80%E6%BA%90%E9%A1%B9%E7%9B%AE/GSManager4'
if ($PublicBase -cne $defaultPublicBase -and $PublicBase -cnotmatch '\Ahttp://127\.0\.0\.1:[0-9]{1,5}\z') {
    throw '发布接收失败：RainS3 公网基址只能是固定的公开发布地址；测试夹具可使用本机回环地址。'
}
if ($UploadBase -cne 'https://uploads.github.com' -and $UploadBase -cnotmatch '\Ahttp://127\.0\.0\.1:[0-9]{1,5}\z') {
    throw '发布接收失败：GitHub 附件上传地址只能是 https://uploads.github.com；测试夹具可使用本机回环地址。'
}
$PublicBase = $PublicBase.TrimEnd('/')
$UploadBase = $UploadBase.TrimEnd('/')
$script:UploadBase = $UploadBase
$script:AllowLoopbackHttp = $PublicBase -cmatch '\Ahttp://127\.0\.0\.1:[0-9]{1,5}\z'
$script:GhCommand = if ($env:GSM_GH_COMMAND) { $env:GSM_GH_COMMAND } else { 'gh' }
$script:TagMessage = $null
$script:IsLightweightTag = $false
$script:IndexTimeout = [TimeSpan]::FromSeconds($IndexTimeoutSeconds)
$script:DownloadTimeout = [TimeSpan]::FromSeconds($DownloadTimeoutSeconds)
$script:UploadTimeout = [TimeSpan]::FromMinutes($UploadTimeoutMinutes)
$isStable = -not $Tag.Contains('-rc.')
$tagPattern = '\Av(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-rc\.[1-9][0-9]*)?\z'

function Fail([string] $Message) { throw "发布接收失败：$Message" }

function Get-Sha256([string] $Path) {
    (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Get-NormalizedText([string] $Text) {
    if ($null -eq $Text) { return '' }
    $Text.Replace("`r`n", "`n").TrimEnd("`n")
}

function Get-NormalizedNotes([string] $Text, [switch] $KeepSignatureBlock) {
    if ($null -eq $Text) { return '' }
    $normalized = $Text.Replace("`r`n", "`n").Replace("`r", "`n")
    if (-not $KeepSignatureBlock) {
        $normalized = $normalized -creplace '(?ms)^-----BEGIN .*?SIGNATURE-----.*\z', ''
    }
    return $normalized.Trim()
}

function Invoke-GhText {
    param([Parameter(Mandatory)] [string[]] $Arguments)
    $global:LASTEXITCODE = 0
    $output = $null
    try {
        $output = & $script:GhCommand @Arguments
    } catch {
        Fail "调用 GitHub CLI 失败（gh $($Arguments -join ' ')）：$($_.Exception.Message)"
    }
    if ($LASTEXITCODE -ne 0) {
        Fail "调用 GitHub CLI 失败（gh $($Arguments -join ' ')）：$((@($output) | ForEach-Object { [string]$_ }) -join "`n")"
    }
    return ((@($output) | ForEach-Object { [string]$_ }) -join "`n")
}

function Invoke-GhJson {
    param([Parameter(Mandatory)] [string[]] $Arguments)
    $text = Invoke-GhText $Arguments
    try {
        return ($text | ConvertFrom-Json)
    } catch {
        Fail "GitHub CLI 返回了无法解析的 JSON（gh $($Arguments -join ' ')）。"
    }
}

function Get-Release {
    Invoke-GhJson @('api', "repos/$Repository/releases/$ReleaseId")
}

# 只处理事件指向的原 Release；保留用户正文，仅核对必填小节和当前状态。
function Get-CheckedRelease {
    $release = Get-Release
    if ($null -eq $release -or [string]$release.id -cne $ReleaseId) {
        Fail "GitHub Release $ReleaseId 不存在或 ID 不符；不处理其他 Release。"
    }
    if ($release.tag_name -cne $Tag) {
        Fail "GitHub Release $ReleaseId 的标签与本次发布标签 $Tag 不一致。"
    }
    if ($release.draft -ne $false) {
        Fail "GitHub Release $ReleaseId 仍是草稿；只处理已发布的预发行 Release。"
    }
    $body = Get-NormalizedText ([string]$release.body)
    if ($body -cnotmatch '(?m)^## 本次更新$' -or $body -cnotmatch '(?m)^## 如何更新$') {
        Fail '原 Release 正文缺少「本次更新」或「如何更新」小节；请修改原正文后重跑本工作流。'
    }
    if ($isStable) {
        if ($release.prerelease -isnot [bool]) { Fail 'GitHub Release 的预发行状态无法识别。' }
    } elseif ($release.prerelease -ne $true) {
        Fail "预发行标签 $Tag 的 GitHub Release 不是预发行状态；不处理。"
    }
    return $release
}

function Assert-Tag {
    $ref = Invoke-GhJson @('api', "repos/$Repository/git/ref/tags/$Tag")
    if ($ref.ref -cne "refs/tags/$Tag") {
        Fail '远端标签引用与本次发布标签不一致；停止发布。'
    }
    $object = $ref.object
    if ($null -eq $object -or $object.sha -cnotmatch '\A[0-9a-f]{40}\z') {
        Fail '远端标签引用无效；停止发布。'
    }
    $script:TagMessage = $null
    $script:IsLightweightTag = $false
    if ($object.type -ceq 'commit') {
        if ($object.sha -cne $TagObject) {
            Fail '远端轻量标签与预检锁定的标签对象不一致；停止发布。'
        }
        if ($object.sha -cne $Commit) {
            Fail '远端标签解析出的提交与本次发布提交不一致；停止发布。'
        }
        $script:IsLightweightTag = $true
        return
    }
    if ($object.type -cne 'tag') {
        Fail '远端标签引用类型无法识别（仅接受提交或附注标签）；停止发布。'
    }
    if ($object.sha -cne $TagObject) {
        Fail '远端附注标签与预检锁定的标签对象不一致；停止发布。'
    }
    for ($depth = 0; $depth -lt 8 -and $object.type -ceq 'tag'; $depth++) {
        if ($object.sha -cnotmatch '\A[0-9a-f]{40}\z') { Fail '附注标签引用无效。' }
        $tagObject = Invoke-GhJson @('api', "repos/$Repository/git/tags/$($object.sha)")
        if ($depth -eq 0) {
            if ($tagObject.tag -cne $Tag -or $tagObject.message -isnot [string] -or [string]::IsNullOrEmpty($tagObject.message)) {
                Fail '无法读取已锁定附注标签的名称或说明。'
            }
            $script:TagMessage = [string]$tagObject.message
        }
        $object = $tagObject.object
    }
    if ($null -eq $object -or $object.type -cne 'commit' -or $object.sha -cne $Commit) {
        Fail '远端标签解析出的提交与本次发布提交不一致；停止发布。'
    }
}

function Assert-Entry($Entry, [string] $ExpectedFile, [string] $ExpectedKey, [string] $Label) {
    if ($null -eq $Entry) { Fail "RainS3 最新索引缺少 $Label。" }
    if ($Entry.file -cne $ExpectedFile) { Fail "$Label 的文件名与约定不符。" }
    $expectedUrl = "$PublicBase/$ExpectedKey"
    if ($Entry.url -cne $expectedUrl) { Fail "$Label 的下载地址不是固定公网基址下的受控对象路径。" }
    if ($null -eq $Entry.bytes -or $Entry.bytes -is [bool] -or ($Entry.bytes -isnot [int] -and $Entry.bytes -isnot [long]) -or [long]$Entry.bytes -le 0) {
        Fail "$Label 的文件大小无效。"
    }
    if ($Entry.sha256 -isnot [string] -or $Entry.sha256 -cnotmatch '\A[0-9a-f]{64}\z') {
        Fail "$Label 的 SHA-256 无效。"
    }
    return @{ File = $ExpectedFile; Key = $ExpectedKey; Url = $expectedUrl; Bytes = [long]$Entry.bytes; Sha256 = $Entry.sha256 }
}

function Compare-Version([string] $Left, [string] $Right) {
    $l = $Left.Substring(1)
    $r = $Right.Substring(1)
    $li = $l.IndexOf('-rc.')
    $ri = $r.IndexOf('-rc.')
    $lbase = if ($li -ge 0) { $l.Substring(0, $li) } else { $l }
    $rbase = if ($ri -ge 0) { $r.Substring(0, $ri) } else { $r }
    $la = $lbase.Split('.')
    $ra = $rbase.Split('.')
    for ($i = 0; $i -lt 3; $i++) {
        $x = [bigint]::Parse($la[$i])
        $y = [bigint]::Parse($ra[$i])
        if ($x -lt $y) { return -1 }
        if ($x -gt $y) { return 1 }
    }
    if ($li -lt 0 -and $ri -lt 0) { return 0 }
    if ($li -lt 0) { return 1 }
    if ($ri -lt 0) { return -1 }
    $x = [bigint]::Parse($l.Substring($li + 4))
    $y = [bigint]::Parse($r.Substring($ri + 4))
    if ($x -lt $y) { return -1 }
    if ($x -gt $y) { return 1 }
    return 0
}

$httpHandler = [System.Net.Http.HttpClientHandler]::new()
$httpHandler.AllowAutoRedirect = $false
$httpHandler.UseCookies = $false
$script:Http = [System.Net.Http.HttpClient]::new($httpHandler)
$script:Http.Timeout = [System.Threading.Timeout]::InfiniteTimeSpan
$null = $script:Http.DefaultRequestHeaders.TryAddWithoutValidation('Cache-Control', 'no-cache')
$null = $script:Http.DefaultRequestHeaders.TryAddWithoutValidation('Pragma', 'no-cache')

$uploadHandler = [System.Net.Http.HttpClientHandler]::new()
$uploadHandler.AllowAutoRedirect = $false
$uploadHandler.UseCookies = $false
$script:UploadHttp = [System.Net.Http.HttpClient]::new($uploadHandler)
$script:UploadHttp.Timeout = [System.Threading.Timeout]::InfiniteTimeSpan

# 只跟随同源重定向；除测试回环外只接受 HTTPS，避免读挂死或 GET 非预期地址。
function Open-HttpResponse([string] $Url, [TimeSpan] $Timeout) {
    $origin = ([Uri]$PublicBase).GetLeftPart([UriPartial]::Authority)
    $current = [Uri]$Url
    $cts = [System.Threading.CancellationTokenSource]::new($Timeout)
    try {
        for ($hop = 0; $hop -le 5; $hop++) {
            $schemeAllowed = ($current.Scheme -ceq 'https') -or
                ($script:AllowLoopbackHttp -and $current.Scheme -ceq 'http' -and $current.Host -ceq '127.0.0.1')
            if (-not $schemeAllowed -or $current.GetLeftPart([UriPartial]::Authority) -cne $origin -or $current.UserInfo) {
                throw "地址策略拒绝：只允许固定 RainS3 来源的 HTTPS 请求，收到 $($current.GetLeftPart([UriPartial]::Authority))。"
            }
            $response = $null
            try {
                $response = $script:Http.GetAsync($current, [System.Net.Http.HttpCompletionOption]::ResponseHeadersRead, $cts.Token).GetAwaiter().GetResult()
            } catch {
                if ($cts.IsCancellationRequested) {
                    throw "请求 $($current.GetLeftPart([UriPartial]::Authority)) 超时（$([int]$Timeout.TotalSeconds) 秒）。"
                }
                throw "请求 $($current.GetLeftPart([UriPartial]::Authority)) 网络失败。"
            }
            $status = [int]$response.StatusCode
            if ($status -in 301, 302, 303, 307, 308) {
                $location = $response.Headers.Location
                $response.Dispose()
                if ($null -eq $location) { throw '地址策略拒绝：重定向响应没有 Location。' }
                $current = if ($location.IsAbsoluteUri) { $location } else { [Uri]::new($current, $location) }
                continue
            }
            return [pscustomobject]@{ Response = $response; TokenSource = $cts }
        }
        throw '地址策略拒绝：重定向次数超过上限。'
    } catch {
        $cts.Dispose()
        throw
    }
}

function Get-PublicText([string] $Url) {
    try {
        $handled = Open-HttpResponse $Url $script:IndexTimeout
    } catch {
        $message = $_.Exception.Message
        if ($message -like '地址策略拒绝*') { return [pscustomobject]@{ Status = -2; Text = $null; Error = $message } }
        return [pscustomobject]@{ Status = -1; Text = $null; Error = $message }
    }
    try {
        $status = [int]$handled.Response.StatusCode
        if ($status -ne 200) { return [pscustomobject]@{ Status = $status; Text = $null; Error = $null } }
        $text = $handled.Response.Content.ReadAsStringAsync($handled.TokenSource.Token).GetAwaiter().GetResult()
        return [pscustomobject]@{ Status = 200; Text = $text; Error = $null }
    } catch {
        return [pscustomobject]@{ Status = -1; Text = $null; Error = $_.Exception.Message }
    } finally {
        $handled.Response.Dispose()
        $handled.TokenSource.Dispose()
    }
}

function Get-PublicFile([string] $Url, [string] $Path) {
    try {
        $handled = Open-HttpResponse $Url $script:DownloadTimeout
    } catch {
        if ($_.Exception.Message -like '地址策略拒绝*') { throw }
        return -1
    }
    $stream = $null
    $file = $null
    try {
        $status = [int]$handled.Response.StatusCode
        if ($status -ne 200) { return $status }
        $stream = $handled.Response.Content.ReadAsStreamAsync($handled.TokenSource.Token).GetAwaiter().GetResult()
        $file = [IO.File]::Create($Path)
        $stream.CopyToAsync($file, 81920, $handled.TokenSource.Token).GetAwaiter().GetResult()
        return 200
    } catch {
        return -1
    } finally {
        if ($null -ne $file) { $file.Dispose() }
        if ($null -ne $stream) { $stream.Dispose() }
        $handled.Response.Dispose()
        $handled.TokenSource.Dispose()
    }
}

function Get-VerifiedObject($Object, [string] $Path) {
    for ($try = 1; $try -le 3; $try++) {
        $status = Get-PublicFile $Object.Url $Path
        $reason = $null
        if ($status -eq 200) {
            $item = Get-Item -LiteralPath $Path
            if ($item.Length -eq $Object.Bytes) {
                if ((Get-Sha256 $Path) -ceq $Object.Sha256) { return }
                $reason = 'SHA-256 与索引不一致'
            } else {
                $reason = "大小与索引不一致（实际 $($item.Length)，应为 $($Object.Bytes)）"
            }
        } elseif ($status -eq 404) {
            $reason = '返回 HTTP 404'
        } elseif ($status -eq -1) {
            $reason = '网络请求失败'
        } else {
            $reason = "返回 HTTP $status"
        }
        Remove-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
        if ($try -eq 3) {
            Fail "公网对象 $($Object.Key) $reason；已停止，不发布不同字节的附件。"
        }
        if ($RetrySeconds -gt 0) { Start-Sleep -Seconds $RetrySeconds }
    }
}

# ---------- 1. 核对原 Release 状态 ----------
$manifestPath = [IO.Path]::GetFullPath($PluginManifest)
if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
    Fail "找不到锁定的 Agent 构建清单 $PluginManifest；请检查检出步骤。"
}
$outputRoot = [IO.Path]::GetFullPath($OutputDirectory)
$dockerRoot = [IO.Path]::GetFullPath($DockerInputDirectory)
if (Test-Path -LiteralPath $outputRoot) { Fail "输出目录 $OutputDirectory 已存在；请使用新的目录，避免混入旧制品。" }
if (Test-Path -LiteralPath $dockerRoot) { Fail "Docker 输入目录 $DockerInputDirectory 已存在；请使用新的目录。" }

$release = Get-CheckedRelease
$originalBody = [string]$release.body
$initialPrerelease = $release.prerelease
$alreadyStable = $isStable -and ($initialPrerelease -eq $false)

# ---------- 2. 核对远端标签引用与目标提交 ----------
Assert-Tag

# ---------- 3. 有界轮询公开 latest 索引直到本标签 ----------
$indexUrl = "$PublicBase/latest/release.json"
$index = $null
$pollStart = Get-Date
$deadline = $pollStart.AddMinutes($PollMinutes)
$attempt = 0
while ($true) {
    $attempt++
    $response = Get-PublicText $indexUrl
    if ($response.Status -eq -2) {
        Fail "RainS3 最新索引请求被地址策略拒绝：$($response.Error)"
    }
    if ($response.Status -ne 200) {
        $detail = if ($response.Error) { $response.Error } else { 'HTTP 非 200' }
        Write-Output "RainS3 最新索引暂不可用（HTTP $($response.Status)：$detail），等待标签 $Tag：第 $attempt 次，已等待 $([int]((Get-Date) - $pollStart).TotalMinutes) 分钟。"
        if ($attempt -ge $PollAttempts -or (Get-Date) -ge $deadline) {
            Fail "等待 RainS3 最新索引到标签 $Tag 超时（已尝试 $attempt 次，等待上限 $PollMinutes 分钟，HTTP $($response.Status)）；确认 HPC 已发布该标签后重跑本工作流。"
        }
        if ($PollSeconds -gt 0) { Start-Sleep -Seconds $PollSeconds }
        continue
    }
    $parsed = $null
    try { $parsed = $response.Text | ConvertFrom-Json } catch { Fail 'RainS3 公网最新索引不是有效 JSON；停止发布。' }
    $publishedTag = $parsed.tag
    if ($publishedTag -isnot [string] -or $publishedTag -cnotmatch $tagPattern) {
        Fail 'RainS3 公网最新索引的版本无法识别；停止发布。'
    }
    if ($publishedTag -ceq $Tag) { $index = $parsed; break }
    if ((Compare-Version $publishedTag $Tag) -gt 0) {
        Fail "RainS3 最新索引已是较新版本 $publishedTag，无法取回 $Tag 的同批制品；请核对发布顺序。"
    }
    Write-Output "RainS3 最新索引当前为 $publishedTag，等待标签 $Tag：第 $attempt 次，已等待 $([int]((Get-Date) - $pollStart).TotalMinutes) 分钟。"
    if ($attempt -ge $PollAttempts -or (Get-Date) -ge $deadline) {
        Fail "等待 RainS3 最新索引到标签 $Tag 超时（已尝试 $attempt 次，等待上限 $PollMinutes 分钟，当前为 $publishedTag）；确认 HPC 已发布该标签后重跑本工作流。"
    }
    if ($PollSeconds -gt 0) { Start-Sleep -Seconds $PollSeconds }
}

# ---------- 4. 校验索引、提交、标签对象与预期插件清单 ----------
if ($index.schemaVersion -ne 1) { Fail 'RainS3 最新索引不是 schemaVersion 1。' }
if ($index.tag -cne $Tag) { Fail "RainS3 最新索引标签 $($index.tag) 与本次发布标签 $Tag 不一致。" }
if ($index.prerelease -isnot [bool] -or $index.prerelease -ne (-not $isStable)) {
    Fail 'RainS3 最新索引的 prerelease 与标签类型不符。'
}
$commits = $index.commits
if ($null -eq $commits) { Fail 'RainS3 最新索引缺少 commits。' }
if ($commits.main -cne $Commit -or $commits.agent -cne $Agent -or $commits.panel -cne $Panel) {
    Fail 'RainS3 最新索引的主仓、Agent 或 Panel 提交与本次预检不一致。'
}
if ($commits.tagObject -cne $TagObject) {
    Fail 'RainS3 最新索引的标签对象（commits.tagObject）与本次预检不一致。'
}
if ($index.agentSourceUrl -cne "https://github.com/GSManagerXZ/GSM-agent/tree/$Agent") {
    Fail 'RainS3 最新索引的 agentSourceUrl 与构建提交不符。'
}
$notesEntry = Assert-Entry $index.releaseNotes 'RELEASE-NOTES.md' 'latest/RELEASE-NOTES.md' '发行说明'

$platformNodes = @($index.platforms)
if ($platformNodes.Count -ne 2) { Fail 'RainS3 最新索引必须且只能包含 windows 与 linux 两个平台。' }
$platforms = @{}
foreach ($node in $platformNodes) {
    if ($null -eq $node -or $node.platform -isnot [string] -or $node.platform -cnotin @('windows', 'linux')) {
        Fail 'RainS3 最新索引含无法识别的平台。'
    }
    if ($platforms.ContainsKey($node.platform)) { Fail "RainS3 最新索引重复登记平台 $($node.platform)。" }
    $platforms[$node.platform] = $node
}
if (-not $platforms.ContainsKey('windows') -or -not $platforms.ContainsKey('linux')) {
    Fail 'RainS3 最新索引缺少 windows 或 linux 平台。'
}

$assets = [Collections.Generic.List[object]]::new()
$attachments = [Collections.Generic.List[object]]::new()
$pluginAssets = [Collections.Generic.List[object]]::new()
$suiteByPlatform = @{}

foreach ($platform in 'windows', 'linux') {
    $node = $platforms[$platform]
    if ($node.arch -cne 'x86_64') { Fail "RainS3 最新索引的 $platform 架构不是 x86_64。" }
    $suffix = "$platform-x86_64"
    $extension = if ($platform -ceq 'windows') { 'zip' } else { 'tar.gz' }
    $suite = Assert-Entry $node.suite "gsmanager-$suffix.zip" "latest/gsmanager-$suffix.zip" "$suffix 套件"
    $suite.AssetName = $suite.File
    $suite.Kind = 'suite'
    $suite.Platform = $platform
    $suiteByPlatform[$platform] = $suite
    $assets.Add($suite)

    $nodeAttachments = @($node.attachments)
    if ($nodeAttachments.Count -ne 2) { Fail "$suffix 的附件清单必须且只能包含 LICENSE-GSM-agent.txt 与 SOURCE.txt。" }
    $seenAttachment = @{}
    foreach ($attachment in $nodeAttachments) {
        if ($null -eq $attachment -or $attachment.file -isnot [string] -or $attachment.file -cnotin @('LICENSE-GSM-agent.txt', 'SOURCE.txt')) {
            Fail "$suffix 的附件清单含未知附件。"
        }
        if ($seenAttachment.ContainsKey($attachment.file)) { Fail "$suffix 的附件清单重复登记 $($attachment.file)。" }
        $seenAttachment[$attachment.file] = $true
        $entry = Assert-Entry $attachment $attachment.file "latest/$suffix/plugins/$($attachment.file)" "$suffix $($attachment.file)"
        $entry.AssetName = $entry.File
        $entry.Kind = 'attachment'
        $entry.Platform = $platform
        $attachments.Add($entry)
    }
    if ($seenAttachment.Count -ne 2) { Fail "$suffix 的附件清单不完整。" }

    $nodePlugins = @($node.plugins)
    if ($nodePlugins.Count -lt 1) { Fail "$suffix 的插件清单为空。" }
    $seenIds = @{}
    $seenArtifacts = @{}
    foreach ($plugin in $nodePlugins) {
        if ($null -eq $plugin -or $plugin.id -isnot [string] -or $plugin.id -cnotmatch '\A[A-Za-z0-9][A-Za-z0-9._-]*\z') {
            Fail "$suffix 的插件 ID 无效。"
        }
        if ($plugin.version -isnot [string] -or $plugin.version -cnotmatch '\A[0-9][A-Za-z0-9.+-]*\z') {
            Fail "$suffix 插件 $($plugin.id) 的版本无效。"
        }
        if ($seenIds.ContainsKey($plugin.id)) { Fail "$suffix 的插件清单重复登记 $($plugin.id)。" }
        $seenIds[$plugin.id] = $true
        $artifactName = "gsm-plugin-$($plugin.id)-$($plugin.version.Replace('+', '-'))-$suffix.$extension"
        $objectFile = "gsm-plugin-$($plugin.id)-$suffix.$extension"
        if ($plugin.file -cne $objectFile) { Fail "$suffix 插件 $($plugin.id) 的对象文件名与约定不符。" }
        if ($plugin.artifactFile -cne $artifactName) { Fail "$suffix 插件 $($plugin.id) 的附件文件名与约定不符。" }
        if ($seenArtifacts.ContainsKey($artifactName)) { Fail "$suffix 的插件附件名重复：$artifactName。" }
        $seenArtifacts[$artifactName] = $true
        $entry = Assert-Entry $plugin $objectFile "latest/$suffix/plugins/$objectFile" "$suffix 插件 $($plugin.id)"
        $entry.AssetName = $artifactName
        $entry.Kind = 'plugin'
        $entry.Platform = $platform
        $entry.Id = $plugin.id
        $entry.Version = $plugin.version
        $assets.Add($entry)
        $pluginAssets.Add($entry)
    }
}

# 预期插件清单来自标签锁定的 Agent 构建清单，而不是索引自身。
$catalog = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
$catalogPlugins = @($catalog.plugins)
if ($catalogPlugins.Count -lt 1) { Fail '锁定的 Agent 构建清单没有插件。' }
foreach ($platform in 'windows', 'linux') {
    $expected = @($catalogPlugins | Where-Object {
            $targets = if ($null -eq $_.supportedTargets) { @() } else { @($_.supportedTargets) }
            $targets.Count -eq 0 -or @($targets | Where-Object { $_.os -ceq $platform -and $_.arch -ceq 'x86_64' }).Count -gt 0
        } | ForEach-Object { "$($_.id)@$($_.version)" } | Sort-Object)
    $actual = @($pluginAssets | Where-Object { $_.Platform -ceq $platform } | ForEach-Object { "$($_.Id)@$($_.Version)" } | Sort-Object)
    if (($expected -join "`n") -cne ($actual -join "`n")) {
        $missing = @($expected | Where-Object { $_ -cnotin $actual })
        $extra = @($actual | Where-Object { $_ -cnotin $expected })
        Fail "RainS3 索引中 $platform 的插件清单与锁定的 build-manifest.json 不一致；缺少：$($missing -join '、')；多出：$($extra -join '、')。"
    }
}

# ---------- 5. 下载并逐件校验同批制品 ----------
$work = Join-Path ([IO.Path]::GetTempPath()) ('gsm-receive-' + [guid]::NewGuid())
$null = New-Item -ItemType Directory -Path $outputRoot
$null = New-Item -ItemType Directory -Path $work
try {
    foreach ($asset in $assets) {
        Get-VerifiedObject $asset (Join-Path $outputRoot $asset.AssetName)
    }
    foreach ($attachment in $attachments) {
        $attachment.Path = Join-Path $work "$($attachment.Platform)-$($attachment.AssetName)"
        Get-VerifiedObject $attachment $attachment.Path
    }
    Get-VerifiedObject $notesEntry (Join-Path $work 'RELEASE-NOTES.md')
    $publicNotes = Get-Content -LiteralPath (Join-Path $work 'RELEASE-NOTES.md') -Raw -Encoding utf8
    if ($script:IsLightweightTag) {
        if ((Get-NormalizedNotes $publicNotes -KeepSignatureBlock) -cne (Get-NormalizedNotes $originalBody -KeepSignatureBlock)) {
            Fail 'RainS3 的 RELEASE-NOTES.md 与原 Release 正文不一致；停止发布。'
        }
    } elseif ((Get-NormalizedNotes $publicNotes) -cne (Get-NormalizedNotes $script:TagMessage)) {
        Fail 'RainS3 的 RELEASE-NOTES.md 与已锁定标签附注的发行说明不一致；停止发布。'
    }

    $finalAssets = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
    foreach ($asset in $assets) {
        $finalAssets[$asset.AssetName] = @{ Bytes = $asset.Bytes; Sha256 = $asset.Sha256 }
    }
    foreach ($name in 'LICENSE-GSM-agent.txt', 'SOURCE.txt') {
        $windows = @($attachments | Where-Object { $_.AssetName -ceq $name -and $_.Platform -ceq 'windows' })
        $linux = @($attachments | Where-Object { $_.AssetName -ceq $name -and $_.Platform -ceq 'linux' })
        if ($windows.Count -ne 1 -or $linux.Count -ne 1) { Fail "双平台缺少唯一的 $name 附件。" }
        $windowsText = Get-NormalizedText (Get-Content -LiteralPath $windows[0].Path -Raw -Encoding utf8)
        $linuxText = Get-NormalizedText (Get-Content -LiteralPath $linux[0].Path -Raw -Encoding utf8)
        if ($windowsText -cne $linuxText) { Fail "双平台的 $name 内容不一致；停止发布。" }
        if ($name -ceq 'SOURCE.txt') {
            $urls = @($windowsText -split "`n" | Where-Object { $_ -cmatch '\Ahttps?://' })
            $agentUrl = "https://github.com/GSManagerXZ/GSM-agent/tree/$Agent"
            $panelUrl = "https://github.com/GSManagerXZ/GSM-panel/tree/$Panel"
            if ($urls.Count -ne 2 -or -not ($urls -ccontains $agentUrl) -or -not ($urls -ccontains $panelUrl)) {
                Fail 'SOURCE.txt 的仓库地址与锁定的 Agent/Panel 提交不一致；停止发布。'
            }
        }
        $target = Join-Path $outputRoot $name
        Copy-Item -LiteralPath $windows[0].Path -Destination $target
        $finalAssets[$name] = @{ Bytes = [long](Get-Item -LiteralPath $target).Length; Sha256 = Get-Sha256 $target }
    }

    $sumsLines = @($finalAssets.Keys | Sort-Object | ForEach-Object { "$($finalAssets[$_].Sha256)  $_" })
    $sumsPath = Join-Path $outputRoot 'SHA256SUMS.txt'
    [IO.File]::WriteAllText($sumsPath, (($sumsLines -join "`n") + "`n"))
    $finalAssets['SHA256SUMS.txt'] = @{ Bytes = [long](Get-Item -LiteralPath $sumsPath).Length; Sha256 = Get-Sha256 $sumsPath }

    # 稳定标签才需要给 Docker 构建准备同批 Linux 套件与兼容的 inventory 布局。
    if ($isStable) {
        $null = New-Item -ItemType Directory -Path $dockerRoot
        Copy-Item -LiteralPath (Join-Path $outputRoot 'gsmanager-linux-x86_64.zip') -Destination (Join-Path $dockerRoot 'gsmanager-linux-x86_64.zip')
        $linuxPlugins = @($pluginAssets | Where-Object { $_.Platform -ceq 'linux' } | Sort-Object { $_.Id })
        $inventory = [ordered]@{
            platform     = 'linux'
            arch         = 'x86_64'
            layoutVersion = 2
            suiteSha256  = $suiteByPlatform['linux'].Sha256
            plugins      = @($linuxPlugins | ForEach-Object {
                    [ordered]@{ id = $_.Id; version = $_.Version; file = "plugins/$($_.AssetName)"; sha256 = $_.Sha256 }
                })
        }
        $inventory | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $dockerRoot 'inventory.json') -Encoding utf8NoBOM
    }
} finally {
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}

# ---------- 6. 核对并上传原 Release 附件 ----------
function Get-ReleaseAssets($Release) {
    if ($null -eq $Release.assets) { return ,@() }
    return ,@($Release.assets)
}

function Assert-ReleaseAssets($Release, [switch] $RequireComplete) {
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($asset in (Get-ReleaseAssets $Release)) {
        $name = [string]$asset.name
        if (-not $finalAssets.ContainsKey($name)) {
            Fail "GitHub Release 含预期之外的附件 $name；请人工核对后重跑。"
        }
        if (-not $seen.Add($name)) { Fail "GitHub Release 含重复附件 $name。" }
        $want = $finalAssets[$name]
        if ($asset.state -cne 'uploaded' -or [long]$asset.size -ne [long]$want.Bytes -or $asset.digest -cne "sha256:$($want.Sha256)") {
            Fail "GitHub Release 附件 $name 与同批已校验制品不同或上传未完成；不覆盖，请人工核对。"
        }
    }
    if ($RequireComplete -and $seen.Count -ne $finalAssets.Count) {
        $missing = @($finalAssets.Keys | Where-Object { -not $seen.Contains($_) } | Sort-Object)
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
    $uri = [Uri]"$($script:UploadBase)/repos/$Repository/releases/$ReleaseId/assets?name=$([Uri]::EscapeDataString($AssetName))"
    $expectedOrigin = ([Uri]$script:UploadBase).GetLeftPart([UriPartial]::Authority)
    $schemeAllowed = ($uri.Scheme -ceq 'https') -or
        ($script:AllowLoopbackHttp -and $uri.Scheme -ceq 'http' -and $uri.Host -ceq '127.0.0.1')
    if (-not $schemeAllowed -or $uri.GetLeftPart([UriPartial]::Authority) -cne $expectedOrigin -or $uri.UserInfo) {
        Fail 'GitHub Release 附件上传地址不符合固定 uploads.github.com 约束；停止上传。'
    }
    $cts = [System.Threading.CancellationTokenSource]::new($script:UploadTimeout)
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
            Fail "上传 GitHub Release 附件 $AssetName 超时（$UploadTimeoutMinutes 分钟）或网络失败；请重跑本工作流。"
        }
        $status = [int]$response.StatusCode
        try {
            $body = $response.Content.ReadAsStringAsync($cts.Token).GetAwaiter().GetResult()
        } catch {
            Fail "读取上传 GitHub Release 附件 $AssetName 的响应超时或失败；请核对 Release 附件后重跑。"
        }
        if ($status -ne 201) {
            Fail "上传 GitHub Release 附件 $AssetName 失败（HTTP $status）；请核对令牌权限、Release 状态和附件后重跑。"
        }
        $asset = $null
        try { $asset = $body | ConvertFrom-Json } catch { Fail "上传 $AssetName 后 GitHub 返回了无法解析的响应；请重跑本工作流。" }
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

$release = Get-CheckedRelease
if ((Get-NormalizedText ([string]$release.body)) -cne (Get-NormalizedText $originalBody)) {
    Fail '原 Release 正文在核对期间发生变化；停止，请重跑本工作流。'
}
if ($release.prerelease -ne $initialPrerelease) {
    Fail '原 Release 的预发行状态在核对期间发生变化；停止，请重跑本工作流。'
}

if ($alreadyStable) {
    $null = Assert-ReleaseAssets $release -RequireComplete
    Write-Output "标签 $Tag 的 GitHub Release 已是正式状态且附件完整；未修改任何内容。"
    return
}

$seen = Assert-ReleaseAssets $release
$missingNames = @($finalAssets.Keys | Where-Object { -not $seen.Contains($_) } | Sort-Object)
if ($missingNames.Count -gt 0) {
    $release = Get-CheckedRelease
    if ($release.prerelease -ne $true) { Fail '原 Release 在附件上传前不再是预发行状态；停止。' }
    Assert-Tag
    foreach ($name in $missingNames) {
        $want = $finalAssets[$name]
        Send-ReleaseAsset $name (Join-Path $outputRoot $name) ([long]$want.Bytes) ([string]$want.Sha256)
    }
}

$release = Get-Release
if ([string]$release.id -cne $ReleaseId -or $release.tag_name -cne $Tag -or $release.draft -ne $false) {
    Fail '上传后 GitHub Release 身份或状态发生变化；请人工核对。'
}
$null = Assert-ReleaseAssets $release -RequireComplete
if ($isStable -and $release.prerelease -eq $true) {
    Assert-Tag
    $null = Invoke-GhText @('api', '-X', 'PATCH', "repos/$Repository/releases/$ReleaseId", '-F', 'prerelease=false')
    $release = Get-Release
    if ([string]$release.id -cne $ReleaseId -or $release.tag_name -cne $Tag -or $release.draft -ne $false) {
        Fail '转正后 GitHub Release 身份或状态发生变化；请人工核对。'
    }
    if ($release.prerelease -ne $false) {
        Fail '稳定标签的 GitHub Release 转正未生效；请核对后重跑本工作流。'
    }
}
if (-not $isStable -and $release.prerelease -ne $true) {
    Fail '预发行标签的 GitHub Release 状态被改变；请人工核对。'
}
if ((Get-NormalizedText ([string]$release.body)) -cne (Get-NormalizedText $originalBody)) {
    Fail 'GitHub Release 正文被修改；这不应发生，请人工核对。'
}
$null = Assert-ReleaseAssets $release -RequireComplete
$state = if ($isStable) { '已设为正式版' } else { '保持预发行' }
Write-Output "已核对标签 $Tag（$($finalAssets.Count) 个附件）并上传原 GitHub Release（ID $ReleaseId）；$state。"
