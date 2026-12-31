$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$scriptPath = Join-Path $PSScriptRoot 'publish-github-release.ps1'
$root = (New-Item -ItemType Directory -Path (Join-Path ([IO.Path]::GetTempPath()) ('gsm-publish-test-' + [guid]::NewGuid()))).FullName

$Repository = 'GSManagerXZ/GameServerManager'
$RunId = '1001'
$Commit = '1' * 40
$Agent = '2' * 40
$Panel = '3' * 40
$TreeSha = '4' * 40
$AnnotatedTagObject = 'a' * 40
$statePath = Join-Path $root 'state.json'
$ghLog = Join-Path $root 'gh.log'
$uploadLog = Join-Path $root 'uploads.log'
$manifestPath = Join-Path $root 'build-manifest.json'
$artifactRoot = Join-Path $root 'artifacts'
$portFile = Join-Path $root 'port.txt'
$stopFile = Join-Path $root 'stop.txt'

$manifest = [ordered]@{
    plugins = @(
        [ordered]@{ id = 'demo.echo'; version = '0.2.0'; supportedTargets = @(@{ os = 'windows'; arch = 'x86_64' }, @{ os = 'linux'; arch = 'x86_64' }) },
        [ordered]@{ id = 'process.docker'; version = '0.2.21+build1'; supportedTargets = @(@{ os = 'linux'; arch = 'x86_64' }) },
        [ordered]@{ id = 'file.manager'; version = '0.2.5'; supportedTargets = @(@{ os = 'windows'; arch = 'x86_64' }, @{ os = 'linux'; arch = 'x86_64' }) }
    )
}
[IO.File]::WriteAllText($manifestPath, ($manifest | ConvertTo-Json -Depth 10))

function Get-Sha256([string] $Path) { (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant() }
function Get-Sha256Bytes([byte[]] $Bytes) { [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($Bytes)).ToLowerInvariant() }
function Write-Json([string] $Path, $Value) { [IO.File]::WriteAllText($Path, ($Value | ConvertTo-Json -Depth 30)) }
function Get-State { Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json -AsHashtable }
function Clear-Logs { foreach ($path in $ghLog, $uploadLog) { if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force } } }
function Get-Calls { if (-not (Test-Path -LiteralPath $ghLog)) { return @() }; return @(Get-Content -LiteralPath $ghLog | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json }) }
function Get-Uploads { if (-not (Test-Path -LiteralPath $uploadLog)) { return @() }; return @(Get-Content -LiteralPath $uploadLog | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json }) }
function Get-PatchCalls { return @(Get-Calls | Where-Object { $_.args.Count -ge 2 -and $_.args[0] -ceq 'api' -and (($_.args -join ' ') -cmatch 'PATCH') }) }
function Assert-Equal([string] $Actual, [string] $Expected, [string] $Message) { if ($Actual -cne $Expected) { throw "$Message（实际：$Actual；预期：$Expected）" } }
function Assert-Fails {
    param([scriptblock] $Action, [string] $Expected)
    try { $null = & $Action }
    catch {
        if ($_.Exception.Message -notlike "*$Expected*") { throw "预期失败包含「$Expected」，实际：$($_.Exception.Message)" }
        return
    }
    throw "预期失败（$Expected）但脚本成功。"
}
function Assert-NoReleaseWrites {
    if ((Get-Uploads).Count -ne 0) { throw '失败场景不应上传附件。' }
    if ((Get-PatchCalls).Count -ne 0) { throw '失败场景不应修改 Release 状态。' }
}

function New-Artifacts {
    if (Test-Path -LiteralPath $artifactRoot) { Remove-Item -LiteralPath $artifactRoot -Recurse -Force }
    foreach ($platform in 'windows', 'linux') {
        $suffix = "$platform-x86_64"
        $ext = if ($platform -ceq 'windows') { 'zip' } else { 'tar.gz' }
        $dir = Join-Path $artifactRoot $suffix
        $pluginDir = Join-Path $dir 'plugins'
        $null = New-Item -ItemType Directory -Path $pluginDir -Force
        $plugins = @()
        foreach ($plugin in @($manifest.plugins)) {
            $targets = @($plugin.supportedTargets)
            if (@($targets | Where-Object { $_.os -ceq $platform -and $_.arch -ceq 'x86_64' }).Count -eq 0) { continue }
            $name = "gsm-plugin-$($plugin.id)-$($plugin.version.Replace('+', '-'))-$suffix.$ext"
            $bytes = [Text.Encoding]::UTF8.GetBytes("fixture $($plugin.id) $platform`n")
            [IO.File]::WriteAllBytes((Join-Path $pluginDir $name), $bytes)
            $plugins += [ordered]@{ id = $plugin.id; version = $plugin.version; file = "plugins/$name"; sha256 = (Get-Sha256Bytes $bytes) }
        }
        [IO.File]::WriteAllText((Join-Path $pluginDir 'LICENSE-GSM-agent.txt'), "fixture license`n")
        $source = "Agent、Panel 与随附插件及安装入口的构建提交（需有仓库读取权限）：`nhttps://github.com/GSManagerXZ/GSM-agent/tree/$Agent`nhttps://github.com/GSManagerXZ/GSM-panel/tree/$Panel`n发行包不附源码归档。`n"
        [IO.File]::WriteAllText((Join-Path $pluginDir 'SOURCE.txt'), $source)
        $suitePath = Join-Path $dir "gsmanager-$suffix.zip"
        $zip = [IO.Compression.ZipFile]::Open($suitePath, [IO.Compression.ZipArchiveMode]::Create)
        try {
            $innerName = "gsmanager-$suffix.$ext"
            $innerBytes = [Text.Encoding]::UTF8.GetBytes("fixture inner $platform`n")
            $entry = $zip.CreateEntry($innerName, [IO.Compression.CompressionLevel]::NoCompression)
            $stream = $entry.Open(); $stream.Write($innerBytes, 0, $innerBytes.Length); $stream.Dispose()
            $sumsBytes = [Text.Encoding]::UTF8.GetBytes("fixture sums $platform`n")
            $entry = $zip.CreateEntry("SHA256SUMS-$suffix.txt", [IO.Compression.CompressionLevel]::NoCompression)
            $stream = $entry.Open(); $stream.Write($sumsBytes, 0, $sumsBytes.Length); $stream.Dispose()
            if ($platform -ceq 'linux') {
                $filePlugin = @($plugins | Where-Object { $_.id -ceq 'file.manager' })[0]
                $comboBytes = [IO.File]::ReadAllBytes((Join-Path $pluginDir (Split-Path -Leaf $filePlugin.file)))
                $entry = $zip.CreateEntry('web-upgrade/file-components-linux-x86_64.tar.gz', [IO.Compression.CompressionLevel]::NoCompression)
                $stream = $entry.Open(); $stream.Write($comboBytes, 0, $comboBytes.Length); $stream.Dispose()
            }
        } finally { $zip.Dispose() }
        $inventory = [ordered]@{ platform = $platform; arch = 'x86_64'; layoutVersion = 2; suiteSha256 = (Get-Sha256 $suitePath); plugins = $plugins }
        [IO.File]::WriteAllText((Join-Path $dir 'inventory.json'), ($inventory | ConvertTo-Json -Depth 10))
    }
}

function Write-State {
    param(
        [string] $Tag,
        [string] $ReleaseId,
        [string] $TagType = 'lightweight',
        [string] $Body = '正文内容任意，发布脚本不得读取或比较',
        [object[]] $Assets = @(),
        [int] $FlipAfterReads = 0
    )
    $tagObject = if ($TagType -ceq 'annotated') { $AnnotatedTagObject } else { $Commit }
    $refs = @{}
    $tags = @{}
    if ($TagType -ceq 'annotated') {
        $refs[$Tag] = [ordered]@{ ref = "refs/tags/$Tag"; object = [ordered]@{ type = 'tag'; sha = $tagObject } }
        $tags[$tagObject] = [ordered]@{ tag = $Tag; object = [ordered]@{ type = 'commit'; sha = $Commit }; message = '标签附注也不得成为门槛' }
    } else {
        $refs[$Tag] = [ordered]@{ ref = "refs/tags/$Tag"; object = [ordered]@{ type = 'commit'; sha = $Commit } }
    }
    $state = [ordered]@{
        release = [ordered]@{ id = [long]$ReleaseId; tag_name = $Tag; name = $Tag; draft = $false; prerelease = $true; body = $Body; html_url = "https://github.com/$Repository/releases/tag/$Tag"; assets = @($Assets) }
        refs = $refs
        tags = $tags
        releaseReads = 0
        flipPrereleaseAfterReads = $FlipAfterReads
        commits = @{ $Commit = @{ tree = @{ sha = $TreeSha } } }
        trees = @{ $TreeSha = @{ truncated = $false; tree = @(@{ path = 'GSM-agent'; mode = '160000'; type = 'commit'; sha = $Agent }, @{ path = 'GSM-panel'; mode = '160000'; type = 'commit'; sha = $Panel }) } }
        run = @{ event = 'push'; head_repository = @{ full_name = $Repository }; workflow_id = 123; status = 'completed'; conclusion = 'success'; head_sha = $Commit; head_branch = $Tag }
        workflowId = 123
        jobs = @{ jobs = @(@{ name = '核对发行标签与已锁定提交'; conclusion = 'success' }, @{ name = '打包 windows x86_64'; conclusion = 'success' }, @{ name = '打包 linux x86_64'; conclusion = 'success' }) }
        manifestPath = $manifestPath
        artifactSource = $artifactRoot
    }
    Write-Json $statePath $state
    return $tagObject
}

function Invoke-Publish {
    param(
        [string] $Tag,
        [string] $ReleaseId,
        [string] $TagObject,
        [switch] $Backfill,
        [string] $UploadBase
    )
    $env:GSM_GH_COMMAND = $fakeGhPath
    $env:FAKE_GH_STATE = $statePath
    $env:FAKE_GH_LOG = $ghLog
    $env:GH_TOKEN = 'test-token'
    if ($Backfill) {
        return (& $scriptPath -Repository $Repository -RunId $RunId -Backfill -UploadBase $UploadBase)
    }
    return (& $scriptPath -Repository $Repository -RunId $RunId -ReleaseId $ReleaseId -Tag $Tag -TagObject $TagObject -Commit $Commit -Agent $Agent -Panel $Panel -PluginManifest $manifestPath -ArtifactsDirectory $artifactRoot -UploadBase $UploadBase)
}

New-Artifacts
$expectedCount = 10

$fakeGhPath = Join-Path $root 'fake-gh.ps1'
[IO.File]::WriteAllText($fakeGhPath, @'
param([Parameter(ValueFromRemainingArguments = $true)] [string[]] $Arguments)
$ErrorActionPreference = 'Stop'
$statePath = $env:FAKE_GH_STATE
$logPath = $env:FAKE_GH_LOG
[IO.File]::AppendAllText($logPath, ((@{ args = @($Arguments) } | ConvertTo-Json -Depth 8 -Compress) + "`n"))
$state = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json -AsHashtable
function Save-State { [IO.File]::WriteAllText($statePath, ($state | ConvertTo-Json -Depth 30)) }
function Get-Release {
    if ([int]$state.flipPrereleaseAfterReads -gt 0 -and [int]$state.releaseReads -ge [int]$state.flipPrereleaseAfterReads) {
        $state.release.prerelease = $false
    }
    $state.releaseReads = [int]$state.releaseReads + 1
    Save-State
    return ($state.release | ConvertTo-Json -Depth 30 -Compress)
}
if ($Arguments.Count -ge 3 -and $Arguments[0] -ceq 'run' -and $Arguments[1] -ceq 'view') {
    Write-Output ($state.jobs | ConvertTo-Json -Depth 20 -Compress)
    exit 0
}
if ($Arguments.Count -ge 4 -and $Arguments[0] -ceq 'run' -and $Arguments[1] -ceq 'download') {
    $name = $null; $dir = $null
    for ($i = 3; $i -lt $Arguments.Count; $i++) {
        if ($Arguments[$i] -ceq '--name') { $i++; $name = $Arguments[$i] }
        elseif ($Arguments[$i] -ceq '--dir') { $i++; $dir = $Arguments[$i] }
    }
    if (-not $name -or -not $dir) { throw 'fake gh: run download 缺少 --name 或 --dir' }
    $source = Join-Path $state.artifactSource $name
    if (-not (Test-Path -LiteralPath $source -PathType Container)) { throw "fake gh: 没有 artifact $name" }
    Copy-Item -Path (Join-Path $source '*') -Destination $dir -Recurse -Force
    exit 0
}
if ($Arguments.Count -ge 2 -and $Arguments[0] -ceq 'api') {
    $method = 'GET'
    $fields = @{}
    $endpoint = $null
    for ($i = 1; $i -lt $Arguments.Count; $i++) {
        switch -CaseSensitive ($Arguments[$i]) {
            '-X' { $i++; $method = $Arguments[$i] }
            '-F' { $i++; $pair = $Arguments[$i] -split '=', 2; $fields[$pair[0]] = $pair[1] }
            '-H' { $i++ }
            default { if ($null -eq $endpoint) { $endpoint = $Arguments[$i] } else { throw "fake gh: 意外参数 $($Arguments[$i])" } }
        }
    }
    if ($method -ceq 'GET' -and $endpoint -cmatch '\Arepos/[^/]+/[^/]+/releases/([1-9][0-9]*)\z') {
        Write-Output (Get-Release); exit 0
    }
    if ($method -ceq 'GET' -and $endpoint -cmatch '\Arepos/[^/]+/[^/]+/releases/tags/(.+)\z') {
        if ($state.release.tag_name -cne $Matches[1]) { throw "fake gh: 找不到标签 $($Matches[1]) 的 Release" }
        Write-Output (Get-Release); exit 0
    }
    if ($method -ceq 'GET' -and $endpoint -cmatch '\Arepos/[^/]+/[^/]+/git/ref/tags/(.+)\z') {
        $ref = $state.refs[$Matches[1]]
        if ($null -eq $ref) { throw "fake gh: 标签 $($Matches[1]) 不存在" }
        Write-Output ($ref | ConvertTo-Json -Depth 20 -Compress); exit 0
    }
    if ($method -ceq 'GET' -and $endpoint -cmatch '\Arepos/[^/]+/[^/]+/git/tags/([0-9a-f]{40})\z') {
        $tagObject = $state.tags[$Matches[1]]
        if ($null -eq $tagObject) { throw "fake gh: 标签对象 $($Matches[1]) 不存在" }
        Write-Output ($tagObject | ConvertTo-Json -Depth 20 -Compress); exit 0
    }
    if ($method -ceq 'GET' -and $endpoint -cmatch '\Arepos/[^/]+/[^/]+/git/commits/([0-9a-f]{40})\z') {
        $commitObject = $state.commits[$Matches[1]]
        if ($null -eq $commitObject) { throw "fake gh: 提交 $($Matches[1]) 不存在" }
        Write-Output ($commitObject | ConvertTo-Json -Depth 20 -Compress); exit 0
    }
    if ($method -ceq 'GET' -and $endpoint -cmatch '\Arepos/[^/]+/[^/]+/git/trees/([0-9a-f]{40})\z') {
        $tree = $state.trees[$Matches[1]]
        if ($null -eq $tree) { throw "fake gh: 树 $($Matches[1]) 不存在" }
        Write-Output ($tree | ConvertTo-Json -Depth 20 -Compress); exit 0
    }
    if ($method -ceq 'GET' -and $endpoint -cmatch '\Arepos/[^/]+/[^/]+/actions/runs/([1-9][0-9]*)\z') {
        Write-Output ($state.run | ConvertTo-Json -Depth 20 -Compress); exit 0
    }
    if ($method -ceq 'GET' -and $endpoint -cmatch '\Arepos/[^/]+/[^/]+/actions/workflows/package-release\.yml\z') {
        Write-Output (@{ id = $state.workflowId } | ConvertTo-Json -Compress); exit 0
    }
    if ($method -ceq 'GET' -and $endpoint -cmatch '\Arepos/GSManagerXZ/GSM-agent/contents/plugins/build-manifest\.json\?ref=([0-9a-f]{40})\z') {
        Write-Output (Get-Content -LiteralPath $state.manifestPath -Raw); exit 0
    }
    if ($method -ceq 'PATCH' -and $endpoint -cmatch '\Arepos/[^/]+/[^/]+/releases/([1-9][0-9]*)\z') {
        foreach ($key in @($fields.Keys)) {
            if ($key -cne 'prerelease') { throw "fake gh: 不允许修改字段 $key" }
            $state.release.prerelease = ($fields[$key] -ceq 'true')
        }
        Save-State
        Write-Output ($state.release | ConvertTo-Json -Depth 30 -Compress)
        exit 0
    }
    throw "fake gh: 意外的 api 调用 $($Arguments -join ' ')"
}
throw "fake gh: 意外命令 $($Arguments -join ' ')"
'@)

$serverScript = Join-Path $root 'server.ps1'
[IO.File]::WriteAllText($serverScript, @'
param([string] $StatePath, [string] $PortFile, [string] $UploadLog, [string] $StopFile)
$ErrorActionPreference = 'Stop'
function Read-Line($stream) {
    $bytes = [Collections.Generic.List[byte]]::new()
    while ($true) {
        $b = $stream.ReadByte()
        if ($b -lt 0) { break }
        if ($b -eq 10) { break }
        if ($b -ne 13) { $bytes.Add([byte]$b) }
    }
    return [Text.Encoding]::ASCII.GetString($bytes.ToArray())
}
$listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
$listener.Start()
[IO.File]::WriteAllText($PortFile, [string]$listener.LocalEndpoint.Port)
try {
    while (-not (Test-Path -LiteralPath $StopFile)) {
        if (-not $listener.Pending()) {
            Start-Sleep -Milliseconds 50
            continue
        }
        $client = $listener.AcceptTcpClient()
        try {
            $stream = $client.GetStream()
            $requestLine = Read-Line $stream
            if ([string]::IsNullOrEmpty($requestLine)) { continue }
            $headers = @{}
            while ($true) {
                $line = Read-Line $stream
                if ([string]::IsNullOrEmpty($line)) { break }
                $idx = $line.IndexOf(':')
                if ($idx -gt 0) { $headers[$line.Substring(0, $idx).Trim().ToLowerInvariant()] = $line.Substring($idx + 1).Trim() }
            }
            $parts = $requestLine -split ' '
            $method = $parts[0]; $target = $parts[1]
            $length = 0
            if ($headers.ContainsKey('content-length')) { $length = [int]$headers['content-length'] }
            $body = [byte[]]::new($length)
            $offset = 0
            while ($offset -lt $length) {
                $n = $stream.Read($body, $offset, $length - $offset)
                if ($n -le 0) { break }
                $offset += $n
            }
            $status = 404; $reason = 'Not Found'
            $responseBytes = [Text.Encoding]::UTF8.GetBytes('{}')
            if ($method -ceq 'POST' -and $target -match '^/repos/[^/]+/[^/]+/releases/([1-9][0-9]*)/assets\?name=(.+)$') {
                $name = [Uri]::UnescapeDataString($Matches[2])
                $state = Get-Content -LiteralPath $StatePath -Raw | ConvertFrom-Json -AsHashtable
                $sha = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($body)).ToLowerInvariant()
                $asset = [ordered]@{ name = $name; state = 'uploaded'; size = $body.Length; digest = "sha256:$sha" }
                $state.release.assets = @(@($state.release.assets) + @($asset))
                [IO.File]::WriteAllText($StatePath, ($state | ConvertTo-Json -Depth 30))
                [IO.File]::AppendAllText($UploadLog, ((@{ name = $name; size = $body.Length; sha256 = $sha } | ConvertTo-Json -Compress) + "`n"))
                $status = 201; $reason = 'Created'
                $responseBytes = [Text.Encoding]::UTF8.GetBytes(($asset | ConvertTo-Json -Compress))
            }
            $head = "HTTP/1.1 $status $reason`r`nContent-Type: application/json`r`nContent-Length: $($responseBytes.Length)`r`nConnection: close`r`n`r`n"
            $headBytes = [Text.Encoding]::ASCII.GetBytes($head)
            $stream.Write($headBytes, 0, $headBytes.Length)
            $stream.Write($responseBytes, 0, $responseBytes.Length)
            $stream.Flush()
        } finally { $client.Close() }
    }
} finally { $listener.Stop() }
'@)

$serverJob = $null
try {
    $serverJob = Start-Job -FilePath $serverScript -ArgumentList @($statePath, $portFile, $uploadLog, $stopFile)
    $deadline = (Get-Date).AddSeconds(20)
    while (-not (Test-Path -LiteralPath $portFile)) {
        if ((Get-Date) -gt $deadline) { throw '本地上传夹具未在 20 秒内启动。' }
        Start-Sleep -Milliseconds 100
    }
    $uploadBase = "http://127.0.0.1:$(Get-Content -LiteralPath $portFile -Raw)"

    # 场景 1：稳定标签、普通标签、任意正文；上传全部附件后转正，重跑幂等。
    $tagObject = Write-State -Tag 'v4.0.0' -ReleaseId '504833040' -TagType 'lightweight' -Body '正文内容任意，发布脚本不得读取或比较'
    Clear-Logs
    $null = Invoke-Publish -Tag 'v4.0.0' -ReleaseId '504833040' -TagObject $tagObject -UploadBase $uploadBase
    Assert-Equal ([string](Get-Uploads).Count) ([string]$expectedCount) '稳定标签应上传全部附件'
    $state = Get-State
    Assert-Equal ([string]$state.release.prerelease) 'False' '稳定标签附件齐全后应转正'
    Assert-Equal ([string]$state.release.body) '正文内容任意，发布脚本不得读取或比较' '发布脚本不应改写正文'
    Assert-Equal ([string]$state.release.assets.Count) ([string]$expectedCount) '稳定标签附件数不符'
    Assert-Equal ([string](Get-PatchCalls).Count) '1' '稳定标签应只 PATCH 一次'
    $names = @($state.release.assets | ForEach-Object { $_.name })
    if ($names -notcontains 'SHA256SUMS.txt' -or $names -notcontains 'LICENSE-GSM-agent.txt' -or $names -notcontains 'SOURCE.txt') { throw '缺少公共附件。' }
    Clear-Logs
    $null = Invoke-Publish -Tag 'v4.0.0' -ReleaseId '504833040' -TagObject $tagObject -UploadBase $uploadBase
    Assert-Equal ([string](Get-Uploads).Count) '0' '重跑不应重复上传'
    Assert-Equal ([string](Get-PatchCalls).Count) '0' '重跑不应再次 PATCH'
    '场景 1 通过：稳定标签上传、转正与幂等。'

    # 场景 2：RC 附注标签；不读附注、不转正。
    $tagObject = Write-State -Tag 'v4.0.0-rc.1' -ReleaseId '504833041' -TagType 'annotated' -Body 'RC 正文也不得成为门槛'
    Clear-Logs
    $null = Invoke-Publish -Tag 'v4.0.0-rc.1' -ReleaseId '504833041' -TagObject $tagObject -UploadBase $uploadBase
    Assert-Equal ([string](Get-Uploads).Count) ([string]$expectedCount) 'RC 应上传全部附件'
    $state = Get-State
    Assert-Equal ([string]$state.release.prerelease) 'True' 'RC 应保持预发行'
    Assert-Equal ([string](Get-PatchCalls).Count) '0' 'RC 不应 PATCH'
    '场景 2 通过：RC 附注标签保持预发行。'

    # 场景 3：只上传缺失附件，已有同摘要附件不重复上传。
    $suite = Join-Path $artifactRoot 'windows-x86_64/gsmanager-windows-x86_64.zip'
    $existing = @{ name = 'gsmanager-windows-x86_64.zip'; state = 'uploaded'; size = (Get-Item -LiteralPath $suite).Length; digest = "sha256:$(Get-Sha256 $suite)" }
    $tagObject = Write-State -Tag 'v4.0.0' -ReleaseId '504833040' -Assets @($existing)
    Clear-Logs
    $null = Invoke-Publish -Tag 'v4.0.0' -ReleaseId '504833040' -TagObject $tagObject -UploadBase $uploadBase
    Assert-Equal ([string](Get-Uploads).Count) ([string]($expectedCount - 1)) '已有正确附件时只应上传缺失项'
    Assert-Equal ([string](Get-State).release.assets.Count) ([string]$expectedCount) '最终附件数不符'
    '场景 3 通过：缺失附件补传与去重。'

    # 场景 4：同名附件摘要不同，拒绝且不写入。
    $bad = @{ name = 'gsmanager-windows-x86_64.zip'; state = 'uploaded'; size = 1; digest = "sha256:$('0' * 64)" }
    $tagObject = Write-State -Tag 'v4.0.0' -ReleaseId '504833040' -Assets @($bad)
    Clear-Logs
    Assert-Fails { Invoke-Publish -Tag 'v4.0.0' -ReleaseId '504833040' -TagObject $tagObject -UploadBase $uploadBase } '与同批已校验制品不同'
    Assert-NoReleaseWrites
    '场景 4 通过：同名不同字节附件被拒绝。'

    # 场景 5：意外附件被拒绝。
    $unexpected = @{ name = 'unexpected.txt'; state = 'uploaded'; size = 1; digest = "sha256:$('0' * 64)" }
    $tagObject = Write-State -Tag 'v4.0.0' -ReleaseId '504833040' -Assets @($unexpected)
    Clear-Logs
    Assert-Fails { Invoke-Publish -Tag 'v4.0.0' -ReleaseId '504833040' -TagObject $tagObject -UploadBase $uploadBase } '预期之外的附件'
    Assert-NoReleaseWrites
    '场景 5 通过：意外附件被拒绝。'

    # 场景 6：制品篡改（插件摘要不符）被拒绝。
    $pluginPath = Join-Path $artifactRoot 'windows-x86_64/plugins/gsm-plugin-demo.echo-0.2.0-windows-x86_64.zip'
    $original = [IO.File]::ReadAllBytes($pluginPath)
    [IO.File]::WriteAllBytes($pluginPath, ($original + [byte]0x20))
    try {
        $tagObject = Write-State -Tag 'v4.0.0' -ReleaseId '504833040'
        Clear-Logs
        Assert-Fails { Invoke-Publish -Tag 'v4.0.0' -ReleaseId '504833040' -TagObject $tagObject -UploadBase $uploadBase } 'SHA-256 与 inventory.json 不一致'
        Assert-NoReleaseWrites
    } finally { [IO.File]::WriteAllBytes($pluginPath, $original) }
    '场景 6 通过：制品摘要篡改被拒绝。'

    # 场景 7：远端标签引用变化，上传前停止。
    $tagObject = Write-State -Tag 'v4.0.0' -ReleaseId '504833040'
    Clear-Logs
    Assert-Fails { Invoke-Publish -Tag 'v4.0.0' -ReleaseId '504833040' -TagObject ('b' * 40) -UploadBase $uploadBase } '引用已变化'
    Assert-NoReleaseWrites
    '场景 7 通过：标签移动被拒绝。'

    # 场景 8：核对附件期间 Release 被取消预发行，停止上传。
    $tagObject = Write-State -Tag 'v4.0.0' -ReleaseId '504833040' -FlipAfterReads 1
    Clear-Logs
    Assert-Fails { Invoke-Publish -Tag 'v4.0.0' -ReleaseId '504833040' -TagObject $tagObject -UploadBase $uploadBase } '预发行状态'
    Assert-NoReleaseWrites
    '场景 8 通过：上传前状态竞态被拒绝。'

    # 场景 9：历史补发从原成功 run 下载制品，不读正文，按原 Release 上传并转正。
    $tagObject = Write-State -Tag 'v4.0.0' -ReleaseId '504833040' -Body '历史补发也不检查正文'
    Clear-Logs
    $null = Invoke-Publish -Tag 'v4.0.0' -ReleaseId '504833040' -TagObject $tagObject -Backfill -UploadBase $uploadBase
    Assert-Equal ([string](Get-Uploads).Count) ([string]$expectedCount) '历史补发应上传全部附件'
    Assert-Equal ([string](Get-State).release.prerelease) 'False' '历史补发稳定标签应转正'
    '场景 9 通过：历史补发沿用原 run 制品。'

    $windowsLicense = Join-Path $artifactRoot 'windows-x86_64/plugins/LICENSE-GSM-agent.txt'
    $linuxLicense = Join-Path $artifactRoot 'linux-x86_64/plugins/LICENSE-GSM-agent.txt'
    [IO.File]::WriteAllText($windowsLicense, "fixture license`r`n")
    $tagObject = Write-State -Tag 'v4.0.0' -ReleaseId '504833040'
    Clear-Logs
    $null = Invoke-Publish -Tag 'v4.0.0' -ReleaseId '504833040' -TagObject $tagObject -UploadBase $uploadBase
    $license = (Get-State).release.assets | Where-Object name -CEQ 'LICENSE-GSM-agent.txt'
    Assert-Equal $license.digest "sha256:$(Get-Sha256 $linuxLicense)" '仅换行不同时应上传 Linux 许可证原件'
    Assert-Equal ([string](Get-State).release.prerelease) 'False' '许可证仅换行不同时仍应正常核验并转正'

    foreach ($different in "different license`r`n", "fixture`0 license`r`n") {
        [IO.File]::WriteAllText($windowsLicense, $different)
        $tagObject = Write-State -Tag 'v4.0.0' -ReleaseId '504833040'
        Clear-Logs
        Assert-Fails { Invoke-Publish -Tag 'v4.0.0' -ReleaseId '504833040' -TagObject $tagObject -UploadBase $uploadBase } '不只是换行差异'
        Assert-NoReleaseWrites
    }
    '场景 10 通过：许可证仅换行差异放行，真实内容不同仍拒绝。'

    '发布脚本本地夹具全部通过。'
} finally {
    if ($null -ne $serverJob) {
        [IO.File]::WriteAllText($stopFile, 'stop')
        $null = Wait-Job -Job $serverJob -Timeout 5
        if ($serverJob.State -eq 'Running') { Stop-Job -Job $serverJob -ErrorAction SilentlyContinue }
        Remove-Job -Job $serverJob -Force -ErrorAction SilentlyContinue
    }
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}
