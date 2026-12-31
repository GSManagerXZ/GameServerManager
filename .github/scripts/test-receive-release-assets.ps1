$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$scriptPath = Join-Path $PSScriptRoot 'receive-release-assets.ps1'
$root = (New-Item -ItemType Directory -Path (Join-Path ([IO.Path]::GetTempPath()) ('gsm-receive-test-' + [guid]::NewGuid()))).FullName

$script:Repository = 'GSManagerXZ/GameServerManager'
$script:Commit = '1' * 40
$script:Agent = '2' * 40
$script:Panel = '3' * 40
$script:TagObject = '4' * 40
$script:FixturePlugins = @(
    [ordered]@{ id = 'demo.echo'; version = '0.2.0'; supportedTargets = @(@{ os = 'windows'; arch = 'x86_64' }, @{ os = 'linux'; arch = 'x86_64' }) },
    [ordered]@{ id = 'process.docker'; version = '0.2.21+build1'; supportedTargets = @(@{ os = 'linux'; arch = 'x86_64' }) },
    [ordered]@{ id = 'windows.only'; version = '0.1.0'; supportedTargets = @(@{ os = 'windows'; arch = 'x86_64' }) },
    [ordered]@{ id = 'demo.any'; version = '0.3.0' }
)

$serveRoot = Join-Path $root 'serve'
$statePath = Join-Path $root 'state.json'
$ghLog = Join-Path $root 'gh.log'
$uploadLog = Join-Path $root 'uploads.log'
$portFile = Join-Path $root 'port.txt'
$token = 'test-secret-token'
$manifestPath = Join-Path $root 'build-manifest.json'

function Get-Sha256Bytes([byte[]] $Bytes) {
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($Bytes)).ToLowerInvariant()
}

function Write-Bytes([string] $Path, [byte[]] $Bytes) {
    $dir = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $dir)) { $null = New-Item -ItemType Directory -Path $dir -Force }
    [IO.File]::WriteAllBytes($Path, $Bytes)
}

function Write-Json([string] $Path, $Value) {
    $dir = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $dir)) { $null = New-Item -ItemType Directory -Path $dir -Force }
    [IO.File]::WriteAllText($Path, ($Value | ConvertTo-Json -Depth 20))
}

function Get-State {
    Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json -AsHashtable
}

function Reset-Scenario {
    if (Test-Path -LiteralPath $serveRoot) { Remove-Item -LiteralPath $serveRoot -Recurse -Force }
    $null = New-Item -ItemType Directory -Path $serveRoot
    foreach ($path in $statePath, $ghLog, $uploadLog) {
        if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
    }
}

function New-Fixture {
    param(
        [string] $Tag,
        [string] $Base,
        [string] $TagObject,
        [string] $ReleaseId,
        [string] $TagMessage,
        [string] $ReleaseBody = '',
        [string] $PublishedTag = '',
        [string] $NotesText = '',
        [string] $SourceText = '',
        [switch] $Lightweight
    )
    if (-not $ReleaseBody) { $ReleaseBody = $TagMessage }
    if (-not $PublishedTag) { $PublishedTag = $Tag }
    if (-not $NotesText) { $NotesText = $TagMessage }
    if (-not $SourceText) {
        $SourceText = "Build sources (repository access only):`nhttps://github.com/GSManagerXZ/GSM-agent/tree/$($script:Agent)`nhttps://github.com/GSManagerXZ/GSM-panel/tree/$($script:Panel)`nSource archives are not included.`n"
    }
    $latest = Join-Path $serveRoot 'latest'
    $null = New-Item -ItemType Directory -Path $latest -Force
    $platforms = @()
    foreach ($platform in 'windows', 'linux') {
        $suffix = "$platform-x86_64"
        $extension = if ($platform -ceq 'windows') { 'zip' } else { 'tar.gz' }
        $suiteBytes = [Text.Encoding]::UTF8.GetBytes("fixture suite $platform`n")
        $suiteRel = "latest/gsmanager-$suffix.zip"
        Write-Bytes (Join-Path $serveRoot $suiteRel) $suiteBytes
        $suite = [ordered]@{ file = "gsmanager-$suffix.zip"; url = "$Base/$suiteRel"; bytes = $suiteBytes.Length; sha256 = (Get-Sha256Bytes $suiteBytes) }
        $plugins = @()
        foreach ($p in $script:FixturePlugins) {
            $targets = @()
            if ($null -ne $p['supportedTargets']) { $targets = @($p['supportedTargets']) }
            $supported = ($targets.Count -eq 0) -or (@($targets | Where-Object { $_.os -ceq $platform -and $_.arch -ceq 'x86_64' }).Count -gt 0)
            if (-not $supported) { continue }
            $artifactName = "gsm-plugin-$($p.id)-$($p.version.Replace('+', '-'))-$suffix.$extension"
            $objectFile = "gsm-plugin-$($p.id)-$suffix.$extension"
            $rel = "latest/$suffix/plugins/$objectFile"
            $bytes = [Text.Encoding]::UTF8.GetBytes("fixture plugin $($p.id) $platform`n")
            Write-Bytes (Join-Path $serveRoot $rel) $bytes
            $plugins += [ordered]@{ file = $objectFile; url = "$Base/$rel"; bytes = $bytes.Length; sha256 = (Get-Sha256Bytes $bytes); id = $p.id; version = $p.version; artifactFile = $artifactName }
        }
        $attachments = @()
        foreach ($name in 'LICENSE-GSM-agent.txt', 'SOURCE.txt') {
            $rel = "latest/$suffix/plugins/$name"
            $text = if ($name -ceq 'SOURCE.txt') { $SourceText } else { "fixture $name`n" }
            $bytes = [Text.Encoding]::UTF8.GetBytes($text)
            Write-Bytes (Join-Path $serveRoot $rel) $bytes
            $attachments += [ordered]@{ file = $name; url = "$Base/$rel"; bytes = $bytes.Length; sha256 = (Get-Sha256Bytes $bytes) }
        }
        $platforms += [ordered]@{ platform = $platform; arch = 'x86_64'; suite = $suite; plugins = $plugins; attachments = $attachments }
    }
    $notesBytes = [Text.Encoding]::UTF8.GetBytes($NotesText)
    Write-Bytes (Join-Path $serveRoot 'latest/RELEASE-NOTES.md') $notesBytes
    $index = [ordered]@{
        schemaVersion = 1
        tag = $PublishedTag
        prerelease = $PublishedTag.Contains('-rc.')
        commits = [ordered]@{ main = $script:Commit; agent = $script:Agent; panel = $script:Panel; tagObject = $TagObject }
        agentSourceUrl = "https://github.com/GSManagerXZ/GSM-agent/tree/$($script:Agent)"
        releaseNotes = [ordered]@{ file = 'RELEASE-NOTES.md'; url = "$Base/latest/RELEASE-NOTES.md"; bytes = $notesBytes.Length; sha256 = (Get-Sha256Bytes $notesBytes) }
        platforms = $platforms
    }
    Write-Json (Join-Path $serveRoot 'latest/release.json') $index
    $state = [ordered]@{
        release = [ordered]@{ id = [long]$ReleaseId; tag_name = $Tag; name = $Tag; draft = $false; prerelease = $true; body = $ReleaseBody; html_url = "https://github.com/$($script:Repository)/releases/tag/$Tag"; assets = @() }
        refs = @{}
        tags = @{}
    }
    if ($Lightweight) {
        if ($TagObject -cne $script:Commit) { throw '夹具错误：轻量标签对象必须等于锁定提交。' }
        $state.refs[$Tag] = [ordered]@{ ref = "refs/tags/$Tag"; object = [ordered]@{ type = 'commit'; sha = $script:Commit } }
    } else {
        $state.refs[$Tag] = [ordered]@{ ref = "refs/tags/$Tag"; object = [ordered]@{ type = 'tag'; sha = $TagObject } }
        $state.tags[$TagObject] = [ordered]@{ tag = $Tag; object = [ordered]@{ type = 'commit'; sha = $script:Commit }; message = $TagMessage }
    }
    Write-Json $statePath $state
    return @{ Index = $index; Platforms = $platforms }
}

function Get-ExpectedNames($Index) {
    $names = @()
    foreach ($platform in $Index.platforms) {
        $names += $platform.suite.file
        foreach ($plugin in $platform.plugins) { $names += $plugin.artifactFile }
    }
    $names += 'LICENSE-GSM-agent.txt', 'SOURCE.txt', 'SHA256SUMS.txt'
    return @($names | Sort-Object)
}

function Get-GhCalls {
    if (-not (Test-Path -LiteralPath $ghLog)) { return @() }
    return @(Get-Content -LiteralPath $ghLog | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json })
}

function Get-UploadCalls($Calls) {
    return @($Calls | Where-Object { $_.args.Count -ge 2 -and $_.args[0] -ceq 'release' -and $_.args[1] -ceq 'upload' })
}

function Get-PatchCalls($Calls) {
    return @($Calls | Where-Object { $_.args.Count -ge 2 -and $_.args[0] -ceq 'api' -and (($_.args -join ' ') -cmatch 'PATCH') })
}

function Get-UploadEntries {
    if (-not (Test-Path -LiteralPath $uploadLog)) { return @() }
    return @(Get-Content -LiteralPath $uploadLog | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json })
}

function Update-Index([scriptblock] $Mutate) {
    $indexPath = Join-Path $serveRoot 'latest/release.json'
    $index = Get-Content -LiteralPath $indexPath -Raw | ConvertFrom-Json -AsHashtable
    & $Mutate $index
    Write-Json $indexPath $index
}

function Assert-Equal([string] $Actual, [string] $Expected, [string] $Message) {
    if ($Actual -cne $Expected) { throw "$Message（实际：$Actual；预期：$Expected）" }
}

function Assert-NoReleaseWrites {
    $calls = Get-GhCalls
    if ((Get-UploadCalls $calls).Count -ne 0) { throw '失败场景不应调用 gh release upload。' }
    if ((Get-PatchCalls $calls).Count -ne 0) { throw '失败场景不应修改 Release 状态。' }
    if ((Get-UploadEntries).Count -ne 0) { throw '失败场景不应上传任何附件。' }
}

function Invoke-Receive {
    param(
        [string] $Tag,
        [string] $TagObject,
        [string] $ReleaseId,
        [string] $Base,
        [string] $OutputDir,
        [string] $DockerDir,
        [int] $PollAttempts = 1,
        [int] $PollSeconds = 1,
        [int] $PollMinutes = 180,
        [int] $IndexTimeoutSeconds = 20,
        [int] $DownloadTimeoutSeconds = 600
    )
    $env:GSM_GH_COMMAND = $fakeGhPath
    $env:FAKE_GH_STATE = $statePath
    $env:FAKE_GH_LOG = $ghLog
    $env:GH_TOKEN = $token
    $params = @{
        Repository           = $script:Repository
        ReleaseId            = $ReleaseId
        Tag                  = $Tag
        TagObject            = $TagObject
        Commit               = $script:Commit
        Agent                = $script:Agent
        Panel                = $script:Panel
        PluginManifest       = $manifestPath
        OutputDirectory      = $OutputDir
        DockerInputDirectory = $DockerDir
        PollAttempts         = $PollAttempts
        PollSeconds          = $PollSeconds
        PollMinutes          = $PollMinutes
        IndexTimeoutSeconds  = $IndexTimeoutSeconds
        DownloadTimeoutSeconds = $DownloadTimeoutSeconds
        RetrySeconds         = 0
        PublicBase           = $Base
        UploadBase           = $Base
    }
    return (& $scriptPath @params)
}

function Assert-Fails {
    param([scriptblock] $Action, [string] $Expected)
    try {
        $null = & $Action
    } catch {
        if ($_.Exception.Message -notlike "*$Expected*") {
            throw "预期失败包含「$Expected」，实际：$($_.Exception.Message)"
        }
        return
    }
    throw "预期失败（$Expected）但脚本成功。"
}

Write-Json $manifestPath ([ordered]@{ plugins = $script:FixturePlugins })

$fakeGhPath = Join-Path $root 'fake-gh.ps1'
[IO.File]::WriteAllText($fakeGhPath, @'
param([Parameter(ValueFromRemainingArguments = $true)] [string[]] $Arguments)
$ErrorActionPreference = 'Stop'
$statePath = $env:FAKE_GH_STATE
$logPath = $env:FAKE_GH_LOG
[IO.File]::AppendAllText($logPath, ((@{ args = @($Arguments) } | ConvertTo-Json -Depth 6 -Compress) + "`n"))
$state = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json -AsHashtable
function Save-State { [IO.File]::WriteAllText($statePath, ($state | ConvertTo-Json -Depth 20)) }
if ($Arguments.Count -ge 2 -and $Arguments[0] -ceq 'api') {
    $method = 'GET'
    $fields = @{}
    $endpoint = $null
    for ($i = 1; $i -lt $Arguments.Count; $i++) {
        switch -CaseSensitive ($Arguments[$i]) {
            '-X' { $i++; $method = $Arguments[$i] }
            '--method' { $i++; $method = $Arguments[$i] }
            '-F' { $i++; $pair = $Arguments[$i] -split '=', 2; $fields[$pair[0]] = $pair[1] }
            default { if ($null -eq $endpoint) { $endpoint = $Arguments[$i] } else { throw "fake gh: 意外参数 $($Arguments[$i])" } }
        }
    }
    if ($method -ceq 'GET' -and $endpoint -cmatch '\Arepos/[^/]+/[^/]+/releases/([1-9][0-9]*)\z') {
        if ([string]$state.release.id -cne $Matches[1]) { throw "fake gh: release $($Matches[1]) 不存在" }
        Write-Output ($state.release | ConvertTo-Json -Depth 20 -Compress)
        exit 0
    }
    if ($method -ceq 'GET' -and $endpoint -cmatch '\Arepos/[^/]+/[^/]+/git/ref/tags/(.+)\z') {
        $ref = $state.refs[$Matches[1]]
        if ($null -eq $ref) { throw "fake gh: 标签 $($Matches[1]) 不存在" }
        Write-Output ($ref | ConvertTo-Json -Depth 20 -Compress)
        exit 0
    }
    if ($method -ceq 'GET' -and $endpoint -cmatch '\Arepos/[^/]+/[^/]+/git/tags/([0-9a-f]{40})\z') {
        $tagObject = $state.tags[$Matches[1]]
        if ($null -eq $tagObject) { throw "fake gh: 标签对象 $($Matches[1]) 不存在" }
        Write-Output ($tagObject | ConvertTo-Json -Depth 20 -Compress)
        exit 0
    }
    if ($method -ceq 'PATCH' -and $endpoint -cmatch '\Arepos/[^/]+/[^/]+/releases/([1-9][0-9]*)\z') {
        if ([string]$state.release.id -cne $Matches[1]) { throw "fake gh: release $($Matches[1]) 不存在" }
        foreach ($key in @($fields.Keys)) {
            if ($key -cne 'prerelease') { throw "fake gh: 不允许修改字段 $key" }
            $state.release.prerelease = ($fields[$key] -ceq 'true')
        }
        Save-State
        Write-Output ($state.release | ConvertTo-Json -Depth 20 -Compress)
        exit 0
    }
    throw "fake gh: 意外的 api 调用 $($Arguments -join ' ')"
}
throw "fake gh: 意外命令 $($Arguments -join ' ')"
'@)

$serverScript = Join-Path $root 'server.ps1'
[IO.File]::WriteAllText($serverScript, @'
param([string] $Root, [string] $PortFile, [string] $StatePath, [string] $UploadLog, [string] $ExpectedToken)
$ErrorActionPreference = 'Stop'

function Read-HttpLine($stream) {
    $bytes = [Collections.Generic.List[byte]]::new()
    while ($true) {
        $b = $stream.ReadByte()
        if ($b -lt 0) { break }
        if ($b -eq 10) { break }
        if ($b -ne 13) { $bytes.Add([byte]$b) }
    }
    return [Text.Encoding]::ASCII.GetString($bytes.ToArray())
}

function Send-Response($stream, [int] $Status, [string] $Reason, [byte[]] $Bytes, [string] $ExtraHeaders) {
    $head = "HTTP/1.1 $Status $Reason`r`nContent-Length: $($Bytes.Length)`r`nConnection: close`r`n$ExtraHeaders`r`n"
    $headerBytes = [Text.Encoding]::ASCII.GetBytes($head)
    $stream.Write($headerBytes, 0, $headerBytes.Length)
    if ($Bytes.Length -gt 0) { $stream.Write($Bytes, 0, $Bytes.Length) }
    $stream.Flush()
}

$listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
$listener.Start()
[IO.File]::WriteAllText($PortFile, [string]$listener.LocalEndpoint.Port)
while ($true) {
    $client = $listener.AcceptTcpClient()
    try {
        $stream = $client.GetStream()
        $requestLine = Read-HttpLine $stream
        if ([string]::IsNullOrEmpty($requestLine)) { continue }
        $headers = @{}
        while ($true) {
            $line = Read-HttpLine $stream
            if ([string]::IsNullOrEmpty($line)) { break }
            $idx = $line.IndexOf(':')
            if ($idx -gt 0) { $headers[$line.Substring(0, $idx).Trim().ToLowerInvariant()] = $line.Substring($idx + 1).Trim() }
        }
        $parts = $requestLine -split ' '
        $method = $parts[0]
        $target = $parts[1]
        $pathOnly = ($target -split '\?')[0]
        $query = if ($target.IndexOf('?') -ge 0) { $target.Substring($target.IndexOf('?') + 1) } else { '' }

        if ($method -ceq 'POST' -and $pathOnly -match '^/repos/[^/]+/[^/]+/releases/([0-9]+)/assets$') {
            $releaseId = $Matches[1]
            $name = ''
            foreach ($pair in $query -split '&') {
                $kv = $pair -split '=', 2
                if ($kv.Count -eq 2 -and $kv[0] -ceq 'name') { $name = [Uri]::UnescapeDataString($kv[1]) }
            }
            $length = 0
            if ($headers.ContainsKey('content-length')) { $length = [int]$headers['content-length'] }
            $body = [byte[]]::new($length)
            $offset = 0
            while ($offset -lt $length) {
                $n = $stream.Read($body, $offset, $length - $offset)
                if ($n -le 0) { break }
                $offset += $n
            }
            $auth = if ($headers.ContainsKey('authorization')) { [string]$headers['authorization'] } else { '' }
            $authOk = ($auth -ceq "Bearer $ExpectedToken")
            $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($body)).ToLowerInvariant()
            $state = Get-Content -LiteralPath $StatePath -Raw | ConvertFrom-Json -AsHashtable
            $ok = ([string]$state.release.id -ceq $releaseId) -and $authOk -and ($offset -eq $length) -and ($name -cmatch '^[A-Za-z0-9_.-]+$')
            if ($ok) {
                foreach ($asset in @($state.release.assets)) { if ($asset.name -ceq $name) { $ok = $false } }
            }
            $status = 422
            $reason = 'Unprocessable Entity'
            $responseJson = '{"message":"bad upload"}'
            if (-not $authOk) { $status = 401; $reason = 'Unauthorized' }
            if ($ok) {
                $state.release.assets = @($state.release.assets) + @([ordered]@{ name = $name; size = [long]$length; state = 'uploaded'; digest = "sha256:$hash" })
                [IO.File]::WriteAllText($StatePath, ($state | ConvertTo-Json -Depth 20))
                $status = 201
                $reason = 'Created'
                $responseJson = ([ordered]@{ name = $name; size = [long]$length; state = 'uploaded'; digest = "sha256:$hash" } | ConvertTo-Json -Compress)
            }
            [IO.File]::AppendAllText($UploadLog, ((@{ releaseId = $releaseId; name = $name; bytes = $length; authOk = $authOk; status = $status } | ConvertTo-Json -Compress) + "`n"))
            Send-Response $stream $status $reason ([Text.Encoding]::UTF8.GetBytes($responseJson)) "Content-Type: application/json`r`n"
            continue
        }

        if ($method -ceq 'GET') {
            if ((Test-Path -LiteralPath (Join-Path $Root 'slow-index')) -and $pathOnly -ceq '/latest/release.json') {
                Start-Sleep -Seconds 3
            }
            if ((Test-Path -LiteralPath (Join-Path $Root 'redirect-cross')) -and $pathOnly -ceq '/latest/gsmanager-windows-x86_64.zip') {
                Send-Response $stream 302 'Found' ([byte[]]@()) "Location: https://example.com/not-allowed`r`n"
                continue
            }
            if ((Test-Path -LiteralPath (Join-Path $Root 'redirect-same')) -and $pathOnly -ceq '/latest/gsmanager-windows-x86_64.zip' -and $target -notmatch 'same=1') {
                Send-Response $stream 302 'Found' ([byte[]]@()) "Location: /latest/gsmanager-windows-x86_64.zip?same=1`r`n"
                continue
            }
            $file = $null
            if ($pathOnly -ceq '/latest/release.json') {
                $counterFile = Join-Path $Root 'index-counter'
                $count = 0
                if (Test-Path -LiteralPath $counterFile) { $count = [int](Get-Content -LiteralPath $counterFile -Raw) }
                $count++
                [IO.File]::WriteAllText($counterFile, [string]$count)
                if ($count -eq 1 -and (Test-Path -LiteralPath (Join-Path $Root 'index-old.json'))) {
                    $file = Join-Path $Root 'index-old.json'
                } else {
                    $file = Join-Path $Root 'latest/release.json'
                }
            } else {
                $file = Join-Path $Root ($pathOnly.TrimStart('/').Replace('/', [IO.Path]::DirectorySeparatorChar))
            }
            if (Test-Path -LiteralPath $file -PathType Leaf) {
                Send-Response $stream 200 'OK' ([IO.File]::ReadAllBytes($file)) ''
            } else {
                Send-Response $stream 404 'Not Found' ([Text.Encoding]::UTF8.GetBytes('not found')) ''
            }
            continue
        }

        Send-Response $stream 405 'Method Not Allowed' ([Text.Encoding]::UTF8.GetBytes('method not allowed')) ''
    } catch {
    } finally {
        $client.Close()
    }
}
'@)

$pwshPath = (Get-Process -Id $PID).Path
$serverArgs = @{
    FilePath = $pwshPath
    ArgumentList = @('-NoProfile', '-File', $serverScript, $serveRoot, $portFile, $statePath, $uploadLog, $token)
    PassThru = $true
}
if ($IsWindows) { $serverArgs.WindowStyle = 'Hidden' }
$server = Start-Process @serverArgs
$serverPid = $server.Id
$runCounter = 0

function New-RunPaths {
    $script:runCounter++
    $base = Join-Path $root "run-$($script:runCounter)"
    return @{ Output = (Join-Path $base 'release-assets'); Docker = (Join-Path $base 'docker-input') }
}

try {
    $deadline = (Get-Date).AddSeconds(20)
    while (-not (Test-Path -LiteralPath $portFile)) {
        if ((Get-Date) -gt $deadline) { throw '本地 HTTP 夹具启动超时。' }
        Start-Sleep -Milliseconds 100
    }
    $port = [int](Get-Content -LiteralPath $portFile -Raw)
    $base = "http://127.0.0.1:$port"
    $body = "## 本次更新`n`n- 夹具更新。`n`n## 如何更新`n`n- 下载完整套件。`n"
    $stableTag = 'v4.0.0'
    $rcTag = 'v4.0.0-rc.1'
    $rcTagObject = '5' * 40

    # 场景 1：稳定标签，逐件校验后按 release id 上传全部附件并转正。
    Reset-Scenario
    $info = New-Fixture -Tag $stableTag -Base $base -TagObject $script:TagObject -ReleaseId '1001' -TagMessage $body
    $paths = New-RunPaths
    $out1 = Invoke-Receive -Tag $stableTag -TagObject $script:TagObject -ReleaseId '1001' -Base $base -OutputDir $paths.Output -DockerDir $paths.Docker
    if (($out1 -join "`n") -match [regex]::Escape($token)) { throw '脚本输出泄露 GH_TOKEN。' }
    $expectedNames = Get-ExpectedNames $info.Index
    $actualNames = @(Get-ChildItem -LiteralPath $paths.Output -File | ForEach-Object { $_.Name } | Sort-Object)
    Assert-Equal ($actualNames -join ',') ($expectedNames -join ',') '输出附件清单不符'
    $sums = Get-Content -LiteralPath (Join-Path $paths.Output 'SHA256SUMS.txt')
    if ($sums.Count -ne ($expectedNames.Count - 1)) { throw 'SHA256SUMS.txt 条目数量不符。' }
    foreach ($line in $sums) {
        if ($line -cnotmatch '\A([0-9a-f]{64})  ([A-Za-z0-9_.-]+)\z') { throw "SHA256SUMS.txt 行格式无效：$line" }
        $hash = (Get-FileHash -LiteralPath (Join-Path $paths.Output $Matches[2]) -Algorithm SHA256).Hash.ToLowerInvariant()
        Assert-Equal $hash $Matches[1] "SHA256SUMS.txt 与 $($Matches[2]) 不一致"
    }
    $stateAfter = Get-State
    if ($stateAfter.release.prerelease -ne $false) { throw '稳定标签 Release 未转正。' }
    Assert-Equal ([string]$stateAfter.release.body) $body '原 Release 正文被修改'
    $assetNames = @($stateAfter.release.assets | ForEach-Object { $_.name } | Sort-Object)
    Assert-Equal ($assetNames -join ',') ($expectedNames -join ',') 'GitHub Release 附件清单不符'
    $calls = Get-GhCalls
    if ((Get-UploadCalls $calls).Count -ne 0) { throw '不应再调用按 tag 的 gh release upload。' }
    if ((Get-PatchCalls $calls).Count -ne 1) { throw '稳定标签应只调用一次转正 PATCH。' }
    $uploads = Get-UploadEntries
    if ($uploads.Count -ne $expectedNames.Count) { throw '按 release id 上传的附件数量不符。' }
    foreach ($entry in $uploads) {
        if ($entry.releaseId -cne '1001' -or $entry.authOk -ne $true -or $entry.status -ne 201) { throw '上传请求没有绑定原 release id 或缺少令牌。' }
    }
    Assert-Equal (@($uploads | ForEach-Object { $_.name } | Sort-Object) -join ',') ($expectedNames -join ',') '上传附件名不符'
    if ((Get-Content -LiteralPath $uploadLog -Raw) -match [regex]::Escape($token)) { throw '上传日志泄露 GH_TOKEN。' }
    if ((Get-Content -LiteralPath $ghLog -Raw) -match [regex]::Escape($token)) { throw 'GitHub CLI 参数或日志泄露 GH_TOKEN。' }
    $inventory = Get-Content -LiteralPath (Join-Path $paths.Docker 'inventory.json') -Raw | ConvertFrom-Json
    if ($inventory.platform -cne 'linux' -or $inventory.arch -cne 'x86_64' -or $inventory.layoutVersion -ne 2) { throw 'Docker 输入 inventory 平台或布局不符。' }
    Assert-Equal $inventory.suiteSha256 $info.Index.platforms[1].suite.sha256 'Docker 输入 inventory 的套件摘要不符'
    $linuxPlugins = @($info.Index.platforms[1].plugins)
    if (@($inventory.plugins).Count -ne $linuxPlugins.Count) { throw 'Docker 输入 inventory 插件数量不符。' }
    foreach ($plugin in $linuxPlugins) {
        $match = @($inventory.plugins | Where-Object { $_.id -ceq $plugin.id })
        if ($match.Count -ne 1 -or $match[0].version -cne $plugin.version -or $match[0].sha256 -cne $plugin.sha256 -or
            $match[0].file -cne "plugins/$($plugin.artifactFile)") { throw "Docker 输入 inventory 插件 $($plugin.id) 不符。" }
    }
    $dockerZip = Join-Path $paths.Docker 'gsmanager-linux-x86_64.zip'
    Assert-Equal (Get-FileHash -LiteralPath $dockerZip -Algorithm SHA256).Hash.ToLowerInvariant() $info.Index.platforms[1].suite.sha256 'Docker 输入套件字节不符'
    '场景 1 通过：稳定标签按 release id 上传全部附件并转正。'

    # 场景 2：已转正的同一 Release 重跑，不再上传或 PATCH。
    Remove-Item -LiteralPath $ghLog, $uploadLog -Force
    $paths2 = New-RunPaths
    $null = Invoke-Receive -Tag $stableTag -TagObject $script:TagObject -ReleaseId '1001' -Base $base -OutputDir $paths2.Output -DockerDir $paths2.Docker
    $calls2 = Get-GhCalls
    if ((Get-PatchCalls $calls2).Count -ne 0 -or (Get-UploadEntries).Count -ne 0) { throw '已转正重跑不应再上传或 PATCH。' }
    '场景 2 通过：已转正重跑幂等。'

    # 场景 3：RC 标签保持预发行，不转正。
    Reset-Scenario
    $info = New-Fixture -Tag $rcTag -Base $base -TagObject $rcTagObject -ReleaseId '1002' -TagMessage $body
    $paths = New-RunPaths
    $null = Invoke-Receive -Tag $rcTag -TagObject $rcTagObject -ReleaseId '1002' -Base $base -OutputDir $paths.Output -DockerDir $paths.Docker
    $stateAfter = Get-State
    if ($stateAfter.release.prerelease -ne $true) { throw 'RC 标签的 Release 应保持预发行。' }
    $calls = Get-GhCalls
    if ((Get-PatchCalls $calls).Count -ne 0) { throw 'RC 标签不应调用转正 PATCH。' }
    $uploads = Get-UploadEntries
    if ($uploads.Count -ne (Get-ExpectedNames $info.Index).Count) { throw 'RC 标签应上传全部附件。' }
    if (@($uploads | Where-Object { $_.releaseId -cne '1002' }).Count -ne 0) { throw 'RC 上传没有绑定原 release id。' }
    if (Test-Path -LiteralPath $paths.Docker) { throw 'RC 标签不应生成 Docker 输入。' }
    '场景 3 通过：RC 保持预发行且不准备 Docker 输入。'

    # 场景 4：公开索引先是旧标签，轮询到本标签后成功。
    Reset-Scenario
    $info = New-Fixture -Tag $stableTag -Base $base -TagObject $script:TagObject -ReleaseId '1003' -TagMessage $body
    Write-Json (Join-Path $serveRoot 'index-old.json') ([ordered]@{ tag = 'v3.9.9' })
    $paths = New-RunPaths
    $null = Invoke-Receive -Tag $stableTag -TagObject $script:TagObject -ReleaseId '1003' -Base $base -OutputDir $paths.Output -DockerDir $paths.Docker -PollAttempts 2 -PollSeconds 1
    if ((Get-State).release.prerelease -ne $false) { throw '轮询成功后稳定标签应转正。' }
    '场景 4 通过：有界轮询等待到本标签。'

    # 场景 5：索引附注标签对象与预检不一致。
    Reset-Scenario
    $info = New-Fixture -Tag $stableTag -Base $base -TagObject $script:TagObject -ReleaseId '1004' -TagMessage $body
    Update-Index { param($index) $index.commits.tagObject = '9' * 40 }
    $paths = New-RunPaths
    Assert-Fails { Invoke-Receive -Tag $stableTag -TagObject $script:TagObject -ReleaseId '1004' -Base $base -OutputDir $paths.Output -DockerDir $paths.Docker } 'tagObject'
    Assert-NoReleaseWrites
    '场景 5 通过：索引 tagObject 不符被拒绝。'

    # 场景 6：索引缺少构建清单中的插件。
    Reset-Scenario
    $info = New-Fixture -Tag $stableTag -Base $base -TagObject $script:TagObject -ReleaseId '1005' -TagMessage $body
    Update-Index { param($index) $index.platforms[0].plugins = @($index.platforms[0].plugins | Select-Object -Skip 1) }
    $paths = New-RunPaths
    Assert-Fails { Invoke-Receive -Tag $stableTag -TagObject $script:TagObject -ReleaseId '1005' -Base $base -OutputDir $paths.Output -DockerDir $paths.Docker } '插件清单'
    Assert-NoReleaseWrites
    '场景 6 通过：插件清单与构建清单不符被拒绝。'

    # 场景 7：公网文件字节与索引摘要不符。
    Reset-Scenario
    $info = New-Fixture -Tag $stableTag -Base $base -TagObject $script:TagObject -ReleaseId '1006' -TagMessage $body
    $tampered = Join-Path $serveRoot 'latest/gsmanager-windows-x86_64.zip'
    $bytes = [IO.File]::ReadAllBytes($tampered)
    $bytes[0] = $bytes[0] -bxor 0xFF
    [IO.File]::WriteAllBytes($tampered, $bytes)
    $paths = New-RunPaths
    Assert-Fails { Invoke-Receive -Tag $stableTag -TagObject $script:TagObject -ReleaseId '1006' -Base $base -OutputDir $paths.Output -DockerDir $paths.Docker } 'SHA-256 与索引不一致'
    Assert-NoReleaseWrites
    '场景 7 通过：公网字节与索引摘要不符被拒绝。'

    # 场景 8：同标签 Release 已有不同字节的同名附件。
    Reset-Scenario
    $info = New-Fixture -Tag $stableTag -Base $base -TagObject $script:TagObject -ReleaseId '1007' -TagMessage $body
    $state = Get-State
    $state.release.assets = @([ordered]@{ name = 'gsmanager-windows-x86_64.zip'; size = 1; state = 'uploaded'; digest = 'sha256:' + ('0' * 64) })
    Write-Json $statePath $state
    $paths = New-RunPaths
    Assert-Fails { Invoke-Receive -Tag $stableTag -TagObject $script:TagObject -ReleaseId '1007' -Base $base -OutputDir $paths.Output -DockerDir $paths.Docker } '与同批已校验制品不同'
    Assert-NoReleaseWrites
    '场景 8 通过：同标签不同字节的已有附件不被覆盖。'

    # 场景 9：只上传缺失附件，已有正确附件不重复上传。
    Reset-Scenario
    $info = New-Fixture -Tag $stableTag -Base $base -TagObject $script:TagObject -ReleaseId '1008' -TagMessage $body
    $state = Get-State
    $suite = $info.Index.platforms[0].suite
    $state.release.assets = @([ordered]@{ name = $suite.file; size = [long]$suite.bytes; state = 'uploaded'; digest = "sha256:$($suite.sha256)" })
    Write-Json $statePath $state
    $paths = New-RunPaths
    $null = Invoke-Receive -Tag $stableTag -TagObject $script:TagObject -ReleaseId '1008' -Base $base -OutputDir $paths.Output -DockerDir $paths.Docker
    $uploads = Get-UploadEntries
    $expectedNames = Get-ExpectedNames $info.Index
    if (@($uploads | Where-Object { $_.name -ceq $suite.file }).Count -ne 0) { throw '已有正确附件不应重复上传。' }
    if ($uploads.Count -ne ($expectedNames.Count - 1)) { throw '应只补传缺失附件。' }
    $stateAfter = Get-State
    Assert-Equal (@($stateAfter.release.assets | ForEach-Object { $_.name } | Sort-Object) -join ',') (($expectedNames | Sort-Object) -join ',') '补传后附件清单不符'
    '场景 9 通过：只补传缺失附件。'

    # 场景 10：Release 含预期之外的附件。
    Reset-Scenario
    $info = New-Fixture -Tag $stableTag -Base $base -TagObject $script:TagObject -ReleaseId '1009' -TagMessage $body
    $state = Get-State
    $state.release.assets = @([ordered]@{ name = 'unexpected.txt'; size = 1; state = 'uploaded'; digest = 'sha256:' + ('0' * 64) })
    Write-Json $statePath $state
    $paths = New-RunPaths
    Assert-Fails { Invoke-Receive -Tag $stableTag -TagObject $script:TagObject -ReleaseId '1009' -Base $base -OutputDir $paths.Output -DockerDir $paths.Docker } '预期之外的附件'
    Assert-NoReleaseWrites
    '场景 10 通过：预期之外的附件被拒绝。'

    # 场景 11：原 Release 正文缺少必填小节。
    Reset-Scenario
    $badBody = "## 本次更新`n`n- 夹具更新。`n"
    $info = New-Fixture -Tag $stableTag -Base $base -TagObject $script:TagObject -ReleaseId '1010' -TagMessage $body -ReleaseBody $badBody
    $paths = New-RunPaths
    Assert-Fails { Invoke-Receive -Tag $stableTag -TagObject $script:TagObject -ReleaseId '1010' -Base $base -OutputDir $paths.Output -DockerDir $paths.Docker } '缺少「本次更新」或「如何更新」'
    Assert-NoReleaseWrites
    '场景 11 通过：正文缺少必填小节被拒绝。'

    # 场景 12：Release ID 对应的标签与本次发布标签不符。
    Reset-Scenario
    $info = New-Fixture -Tag $stableTag -Base $base -TagObject $script:TagObject -ReleaseId '1011' -TagMessage $body
    $state = Get-State
    $state.release.tag_name = 'v4.0.1'
    Write-Json $statePath $state
    $paths = New-RunPaths
    Assert-Fails { Invoke-Receive -Tag $stableTag -TagObject $script:TagObject -ReleaseId '1011' -Base $base -OutputDir $paths.Output -DockerDir $paths.Docker } '标签与本次发布标签'
    Assert-NoReleaseWrites
    '场景 12 通过：不处理其他 Release。'

    # 场景 13：公网最新索引已超过本次标签。
    Reset-Scenario
    $info = New-Fixture -Tag $stableTag -Base $base -TagObject $script:TagObject -ReleaseId '1012' -TagMessage $body -PublishedTag 'v9.9.9'
    $paths = New-RunPaths
    Assert-Fails { Invoke-Receive -Tag $stableTag -TagObject $script:TagObject -ReleaseId '1012' -Base $base -OutputDir $paths.Output -DockerDir $paths.Docker } '较新版本'
    Assert-NoReleaseWrites
    '场景 13 通过：索引已超过本标签时明确失败。'

    # 场景 14：轮询超时。
    Reset-Scenario
    $info = New-Fixture -Tag $stableTag -Base $base -TagObject $script:TagObject -ReleaseId '1013' -TagMessage $body -PublishedTag 'v3.9.9'
    $paths = New-RunPaths
    Assert-Fails { Invoke-Receive -Tag $stableTag -TagObject $script:TagObject -ReleaseId '1013' -Base $base -OutputDir $paths.Output -DockerDir $paths.Docker -PollAttempts 2 -PollSeconds 1 } '超时'
    Assert-NoReleaseWrites
    '场景 14 通过：轮询超时明确失败。'

    # 场景 15：SOURCE.txt 的仓库地址与锁定的 Agent/Panel 提交不一致。
    Reset-Scenario
    $wrongSource = "Build sources (repository access only):`nhttps://github.com/GSManagerXZ/GSM-agent/tree/$($script:Agent)`nhttps://github.com/GSManagerXZ/GSM-panel/tree/$('0' * 40)`nSource archives are not included.`n"
    $info = New-Fixture -Tag $stableTag -Base $base -TagObject $script:TagObject -ReleaseId '1014' -TagMessage $body -SourceText $wrongSource
    $paths = New-RunPaths
    Assert-Fails { Invoke-Receive -Tag $stableTag -TagObject $script:TagObject -ReleaseId '1014' -Base $base -OutputDir $paths.Output -DockerDir $paths.Docker } 'SOURCE.txt 的仓库地址'
    Assert-NoReleaseWrites
    '场景 15 通过：SOURCE.txt 仓库地址不符被拒绝。'

    # 场景 16：RainS3 的 RELEASE-NOTES.md 与标签附注说明不一致。
    Reset-Scenario
    $info = New-Fixture -Tag $stableTag -Base $base -TagObject $script:TagObject -ReleaseId '1015' -TagMessage $body -NotesText "## 本次更新`n`n- 不同说明。`n`n## 如何更新`n`n- 不同步骤。`n"
    $paths = New-RunPaths
    Assert-Fails { Invoke-Receive -Tag $stableTag -TagObject $script:TagObject -ReleaseId '1015' -Base $base -OutputDir $paths.Output -DockerDir $paths.Docker } 'RELEASE-NOTES.md'
    Assert-NoReleaseWrites
    '场景 16 通过：RELEASE-NOTES.md 与标签附注不一致被拒绝。'

    # 场景 17：跨源重定向被拒绝，不跟随到非固定来源。
    Reset-Scenario
    $info = New-Fixture -Tag $stableTag -Base $base -TagObject $script:TagObject -ReleaseId '1016' -TagMessage $body
    [IO.File]::WriteAllText((Join-Path $serveRoot 'redirect-cross'), '1')
    $paths = New-RunPaths
    Assert-Fails { Invoke-Receive -Tag $stableTag -TagObject $script:TagObject -ReleaseId '1016' -Base $base -OutputDir $paths.Output -DockerDir $paths.Docker } '地址策略拒绝'
    Assert-NoReleaseWrites
    '场景 17 通过：跨源重定向被拒绝。'

    # 场景 18：同源重定向可正常跟随。
    Reset-Scenario
    $info = New-Fixture -Tag $stableTag -Base $base -TagObject $script:TagObject -ReleaseId '1017' -TagMessage $body
    [IO.File]::WriteAllText((Join-Path $serveRoot 'redirect-same'), '1')
    $paths = New-RunPaths
    $null = Invoke-Receive -Tag $stableTag -TagObject $script:TagObject -ReleaseId '1017' -Base $base -OutputDir $paths.Output -DockerDir $paths.Docker
    if ((Get-State).release.prerelease -ne $false) { throw '同源重定向后稳定标签应转正。' }
    if ((Get-UploadEntries).Count -ne (Get-ExpectedNames $info.Index).Count) { throw '同源重定向后附件上传数量不符。' }
    '场景 18 通过：同源重定向可跟随。'

    # 场景 19：索引请求有明确较短超时，超时后按上限失败。
    Reset-Scenario
    $info = New-Fixture -Tag $stableTag -Base $base -TagObject $script:TagObject -ReleaseId '1018' -TagMessage $body
    [IO.File]::WriteAllText((Join-Path $serveRoot 'slow-index'), '1')
    $paths = New-RunPaths
    Assert-Fails { Invoke-Receive -Tag $stableTag -TagObject $script:TagObject -ReleaseId '1018' -Base $base -OutputDir $paths.Output -DockerDir $paths.Docker -PollAttempts 1 -PollMinutes 0 -IndexTimeoutSeconds 1 } '超时'
    Assert-NoReleaseWrites
    '场景 19 通过：索引请求超时受限且按上限失败。'

    # 场景 20：轻量标签指向提交，正文只按 LF 与首尾空白归一后核对，按原 Release 上传并转正。
    Reset-Scenario
    $lightweightBody = "## 本次更新`n`n- 轻量标签更新。`n`n## 如何更新`n`n- 下载完整套件。`n"
    $lightweightReleaseBody = "`r`n" + $lightweightBody.Replace("`n", "`r`n") + "`r`n"
    $info = New-Fixture -Tag $stableTag -Base $base -TagObject $script:Commit -ReleaseId '1019' `
        -TagMessage "## 本次更新`n`n- 不应使用的标签说明。`n`n## 如何更新`n`n- 无。`n" `
        -ReleaseBody $lightweightReleaseBody -NotesText $lightweightBody -Lightweight
    $paths = New-RunPaths
    $null = Invoke-Receive -Tag $stableTag -TagObject $script:Commit -ReleaseId '1019' -Base $base -OutputDir $paths.Output -DockerDir $paths.Docker
    $stateAfter = Get-State
    if ($stateAfter.release.prerelease -ne $false) { throw '轻量标签稳定版未转正。' }
    Assert-Equal ([string]$stateAfter.release.body) $lightweightReleaseBody '轻量标签原 Release 正文被修改'
    if ((Get-UploadEntries).Count -ne (Get-ExpectedNames $info.Index).Count) { throw '轻量标签应上传全部附件。' }
    if (@((Get-GhCalls) | Where-Object { ($_.args -join ' ') -cmatch '/git/tags/' }).Count -ne 0) { throw '轻量标签不应查询附注标签对象。' }
    '场景 20 通过：轻量标签按原 Release 正文核对说明并上传附件、转正。'

    # 场景 21：轻量标签引用不是提交。
    Reset-Scenario
    $info = New-Fixture -Tag $stableTag -Base $base -TagObject $script:Commit -ReleaseId '1020' -TagMessage $body -Lightweight
    $state = Get-State
    $state.refs[$stableTag].object.type = 'tree'
    $state.refs[$stableTag].object.sha = $script:Commit
    Write-Json $statePath $state
    $paths = New-RunPaths
    Assert-Fails { Invoke-Receive -Tag $stableTag -TagObject $script:Commit -ReleaseId '1020' -Base $base -OutputDir $paths.Output -DockerDir $paths.Docker } '引用类型无法识别'
    Assert-NoReleaseWrites
    '场景 21 通过：非提交标签引用被拒绝。'

    # 场景 22：轻量标签的 RainS3 说明与原 Release 正文不一致。
    Reset-Scenario
    $info = New-Fixture -Tag $stableTag -Base $base -TagObject $script:Commit -ReleaseId '1021' -TagMessage $body -Lightweight `
        -ReleaseBody $body -NotesText "## 本次更新`n`n- 不同说明。`n`n## 如何更新`n`n- 不同步骤。`n"
    $paths = New-RunPaths
    Assert-Fails { Invoke-Receive -Tag $stableTag -TagObject $script:Commit -ReleaseId '1021' -Base $base -OutputDir $paths.Output -DockerDir $paths.Docker } 'RELEASE-NOTES.md 与原 Release 正文不一致'
    Assert-NoReleaseWrites
    '场景 22 通过：轻量标签说明与正文不一致被拒绝。'

    # 场景 23：轻量标签正文的签名块是正文内容，不能像附注标签一样被剥离。
    Reset-Scenario
    $signedBody = $body + "`n-----BEGIN PGP SIGNATURE-----`n`nZmFrZQ==`n-----END PGP SIGNATURE-----`n"
    $info = New-Fixture -Tag $stableTag -Base $base -TagObject $script:Commit -ReleaseId '1022' -TagMessage $body -Lightweight `
        -ReleaseBody $signedBody -NotesText $body
    $paths = New-RunPaths
    Assert-Fails { Invoke-Receive -Tag $stableTag -TagObject $script:Commit -ReleaseId '1022' -Base $base -OutputDir $paths.Output -DockerDir $paths.Docker } 'RELEASE-NOTES.md 与原 Release 正文不一致'
    Assert-NoReleaseWrites
    '场景 23 通过：轻量标签正文的签名块不被剥离。'

    # 场景 24：轻量标签 Release 正文仍须包含必填小节。
    Reset-Scenario
    $badLightBody = "## 本次更新`n`n- 轻量标签更新。`n"
    $info = New-Fixture -Tag $stableTag -Base $base -TagObject $script:Commit -ReleaseId '1023' -TagMessage $body -Lightweight `
        -ReleaseBody $badLightBody -NotesText $badLightBody
    $paths = New-RunPaths
    Assert-Fails { Invoke-Receive -Tag $stableTag -TagObject $script:Commit -ReleaseId '1023' -Base $base -OutputDir $paths.Output -DockerDir $paths.Docker } '缺少「本次更新」或「如何更新」'
    Assert-NoReleaseWrites
    '场景 24 通过：轻量标签正文缺少必填小节被拒绝。'

    # 场景 25：远端轻量标签引用与预检锁定的提交不一致。
    Reset-Scenario
    $info = New-Fixture -Tag $stableTag -Base $base -TagObject $script:Commit -ReleaseId '1024' -TagMessage $body -Lightweight
    $state = Get-State
    $state.refs[$stableTag].object.sha = '6' * 40
    Write-Json $statePath $state
    $paths = New-RunPaths
    Assert-Fails { Invoke-Receive -Tag $stableTag -TagObject $script:Commit -ReleaseId '1024' -Base $base -OutputDir $paths.Output -DockerDir $paths.Docker } '轻量标签与预检锁定的标签对象不一致'
    Assert-NoReleaseWrites
    '场景 25 通过：轻量标签引用提交与预检不一致被拒绝。'

    # 场景 26：附注标签仍剥离签名块后与 RainS3 说明比较。
    Reset-Scenario
    $signedTagMessage = $body + "`n-----BEGIN PGP SIGNATURE-----`n`nZmFrZQ==`n-----END PGP SIGNATURE-----`n"
    $info = New-Fixture -Tag $stableTag -Base $base -TagObject $script:TagObject -ReleaseId '1025' `
        -TagMessage $signedTagMessage -ReleaseBody $body -NotesText $body
    $paths = New-RunPaths
    $null = Invoke-Receive -Tag $stableTag -TagObject $script:TagObject -ReleaseId '1025' -Base $base -OutputDir $paths.Output -DockerDir $paths.Docker
    if ((Get-State).release.prerelease -ne $false) { throw '附注标签签名块归一后应成功并转正。' }
    if ((Get-UploadEntries).Count -ne (Get-ExpectedNames $info.Index).Count) { throw '附注标签签名块归一后应上传全部附件。' }
    '场景 26 通过：附注标签签名块仍按原规则剥离。'

    '接收脚本回归通过。'
} finally {
    if ($serverPid) {
        try { Stop-Process -Id $serverPid -Force -ErrorAction SilentlyContinue } catch { }
    }
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}
