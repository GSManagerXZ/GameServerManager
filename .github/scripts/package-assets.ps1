param(
    [Parameter(Mandatory)] [ValidateSet('windows', 'linux')] [string] $Platform,
    [Parameter(Mandatory)] [string] $Signer,
    [Parameter(Mandatory)] [string] $BuildRoot,
    [Parameter(Mandatory)] [string] $OutputDirectory
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$signingKey = $env:GSM_RELEASE_SIGNING_KEY_BASE64
$env:GSM_RELEASE_SIGNING_KEY_BASE64 = $null
if (-not $signingKey) {
    throw '未配置发行签名私钥：请在 release-signing 环境配置 GSM_RELEASE_SIGNING_KEY_BASE64 后重试。'
}

$arch = 'x86_64'
$suffix = "$Platform-$arch"
$extension = if ($Platform -eq 'windows') { 'zip' } else { 'tar.gz' }
$setupName = if ($Platform -eq 'windows') { 'gsm-setup.exe' } else { 'gsm-setup.sh' }
$archiveName = "gsmanager-$suffix.$extension"
$build = @(Get-ChildItem -LiteralPath (Join-Path $BuildRoot 'releases') -Directory -Filter 'release-*')
if ($build.Count -ne 1) { throw '必须有且只有一个本次构建的完整离线包，未发布任何文件。' }
$payload = Join-Path $build[0].FullName 'payload'
$manifestPath = Join-Path $payload 'release-manifest.json'
$manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json -AsHashtable
if ($manifest.os -cne $Platform -or $manifest.arch -cne $arch -or $manifest.formatVersion -ne 3) {
    throw '完整离线包的系统、架构或清单版本不符合预期，未发布任何文件。'
}
foreach ($required in @(@{id = 'gsm-agent'; kind = 'agent'}, @{id = 'gsm-panel'; kind = 'panel'})) {
    if (-not ($manifest.components | Where-Object { $_.id -ceq $required.id -and $_.kind -ceq $required.kind })) {
        throw "完整离线包缺少 $($required.id)，未发布任何文件。"
    }
}
$setup = Get-Item -LiteralPath (Join-Path $build[0].FullName $setupName)
if ($setup.PSIsContainer -or -not $setup.Length) { throw "缺少有效的安装入口 $setupName。" }

$agentRoot = Join-Path $PSScriptRoot '../../GSM-agent'
$catalog = Get-Content -LiteralPath (Join-Path $agentRoot 'plugins/build-manifest.json') -Raw | ConvertFrom-Json -AsHashtable
$expected = @($catalog.plugins | Where-Object {
    -not $_.supportedTargets -or ($_.supportedTargets | Where-Object { $_.os -ceq $Platform -and $_.arch -ceq $arch })
})
$plugins = @($manifest.components | Where-Object kind -CEQ 'plugin')
if (-not $expected.Count -or -not $plugins.Count -or (Compare-Object -CaseSensitive `
    @($expected | ForEach-Object { "$($_.id)@$($_.version)" }) `
    @($plugins | ForEach-Object { "$($_.id)@$($_.version)" }))) {
    throw "完整离线包中的插件与 $suffix 构建清单不一致，未发布任何文件。"
}

if (Test-Path -LiteralPath $OutputDirectory) { throw '输出目录已存在；请使用新的目录重试，避免混入旧制品。' }
$signerPath = (Get-Item -LiteralPath $Signer).FullName
$workspace = New-Item -ItemType Directory -Path (Join-Path ([IO.Path]::GetTempPath()) ('gsm-sign-' + [guid]::NewGuid()))
$scratch = $workspace.FullName
$keyPath = Join-Path $scratch 'owner.pk8'
$staging = Join-Path $scratch 'assets'

function Get-Sha256($path) {
    (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Publish-SignedArchive($inputPath, $fileName) {
    $env:GSM_RELEASE_SIGNING_KEY = $keyPath
    try {
        & $signerPath --sign-package $inputPath (Join-Path $staging $fileName) (Get-Sha256 $inputPath)
    } finally {
        $env:GSM_RELEASE_SIGNING_KEY = $null
    }
}

try {
    if (-not $IsWindows) { chmod 700 -- $scratch }
    try { $keyBytes = [Convert]::FromBase64String($signingKey) }
    catch { throw '发行签名私钥不是有效的 Base64；请重新编码 PKCS#8 DER 文件后重试。' }
    $signingKey = $null
    [IO.File]::WriteAllBytes($keyPath, $keyBytes)
    [Array]::Clear($keyBytes, 0, $keyBytes.Length)
    $null = New-Item -ItemType Directory -Path $staging

    Publish-SignedArchive (Join-Path $build[0].FullName $archiveName) $archiveName
    Copy-Item -LiteralPath $setup.FullName -Destination $staging

    # 插件更新包复用完整包中的确切载荷与摘要，不重新编译插件。
    $splitManifest = Join-Path $scratch 'release-manifest.json'
    foreach ($plugin in $plugins) {
        $components = @($plugin)
        if ($Platform -eq 'linux' -and $plugin.id -ceq 'file.manager') {
            $executor = @($manifest.components | Where-Object { $_.kind -ceq 'fileExecutor' -and $_.id -ceq 'gsm-file-executor' })
            if ($executor.Count -ne 1) { throw 'Linux 文件管理包缺少配套的特权文件执行器。' }
            $components += $executor
        }
        $files = @($manifest.files | Where-Object { $_.path -ceq 'README.md' -or $_.path -clike "docs/$($plugin.id)-*" })
        $paths = @($files.path; $components | ForEach-Object { $_.files.path })
        foreach ($entry in $paths) {
            if ($entry -cnotmatch '^[A-Za-z0-9_][A-Za-z0-9_./-]*$' -or $entry -match '(^|/)\.{1,2}(/|$)') {
                throw '插件清单含不合法的归档路径，未发布任何文件。'
            }
        }
        $name = "gsm-plugin-$($plugin.id)-$($plugin.version.Replace('+', '-'))-$suffix.$extension"
        if ($name -cnotmatch '^[A-Za-z0-9_.-]+$') { throw '插件包文件名不合法，未发布任何文件。' }
        $raw = Join-Path $scratch "unsigned.$extension"
        @{ formatVersion = 2; os = $Platform; arch = $arch; components = $components; files = $files } |
            ConvertTo-Json -Depth 32 -Compress | Set-Content -LiteralPath $splitManifest -Encoding utf8NoBOM
        if ($Platform -eq 'windows') {
            # 用可寻址文件写 ZIP；安装器不接受 bsdtar 生成的数据描述符和扩展字段。
            $stream = [IO.File]::Create($raw)
            try {
                $zip = [IO.Compression.ZipArchive]::new($stream, 'Create')
                try {
                    $null = [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $splitManifest, 'release-manifest.json')
                    foreach ($entry in $paths) {
                        $null = [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, (Join-Path $payload $entry), $entry)
                    }
                } finally { $zip.Dispose() }
            } finally { $stream.Dispose() }
        } else {
            tar --format=ustar -czf $raw -C $scratch 'release-manifest.json' -C $payload @paths
        }
        Publish-SignedArchive $raw $name
    }
    $checksums = Get-ChildItem -LiteralPath $staging -File | Sort-Object Name | ForEach-Object {
        "$(Get-Sha256 $_.FullName)  $($_.Name)"
    }
    [IO.File]::WriteAllText((Join-Path $staging "SHA256SUMS-$suffix.txt"), ($checksums -join "`n") + "`n")
    Copy-Item -LiteralPath $staging -Destination $OutputDirectory -Recurse
} finally {
    # 临时目录由本脚本创建，始终用其已解析的绝对路径清理。
    Remove-Item -LiteralPath $scratch -Recurse -Force
}
