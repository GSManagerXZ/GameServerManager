#Requires -Version 7.4
param(
    [Parameter(Mandatory)] [ValidateSet('windows', 'linux')] [string] $Platform,
    [Parameter(Mandatory)] [string] $BuildRoot,
    [Parameter(Mandatory)] [string] $SignedAssets,
    [Parameter(Mandatory)] [string] $OutputDirectory
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$suffix = "$Platform-x86_64"
$extension = if ($Platform -eq 'windows') { 'zip' } else { 'tar.gz' }
$innerName = "gsmanager-$suffix.$extension"
$setupName = if ($Platform -eq 'windows') { 'gsm-setup.exe' } else { 'gsm-setup.sh' }
$suiteName = "gsmanager-$suffix.zip"
$checksumName = "SHA256SUMS-$suffix.txt"
$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
$agent = git -C (Join-Path $root 'GSM-agent') rev-parse HEAD
$panel = git -C (Join-Path $root 'GSM-panel') rev-parse HEAD
$build = @(Get-ChildItem -LiteralPath (Join-Path $BuildRoot 'releases') -Directory -Filter 'release-*')
if ($build.Count -ne 1 -or (Test-Path -LiteralPath $OutputDirectory)) {
    throw '生成分发套件失败：需要唯一的本批构建和未使用的输出目录。'
}
$manifest = Get-Content -LiteralPath (Join-Path $build[0].FullName 'payload/release-manifest.json') -Raw | ConvertFrom-Json
if ($manifest.os -cne $Platform -or $manifest.arch -cne 'x86_64' -or $manifest.formatVersion -ne 3) {
    throw '生成分发套件失败：内层清单版本、系统或架构与目标不一致。'
}

function Get-Sha256([string] $Path) {
    (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

# 先验证已有签名工序生成的摘要，再按实际外层条目生成面向用户的另一份摘要。
$hashes = [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::Ordinal)
foreach ($line in Get-Content -LiteralPath (Join-Path $SignedAssets $checksumName)) {
    if ($line -cnotmatch '\A([a-f0-9]{64})  ([A-Za-z0-9_.-]+)\z' -or $Matches[2] -in '.', '..' -or
        -not $hashes.TryAdd($Matches[2], $Matches[1])) {
        throw '生成分发套件失败：签名工序输出的摘要清单格式无效或包含重复文件。'
    }
}
$plugins = @($manifest.components | Where-Object kind -CEQ 'plugin' | Sort-Object id | ForEach-Object {
    $name = "gsm-plugin-$($_.id)-$($_.version.Replace('+', '-'))-$suffix.$extension"
    if ($name -cnotmatch '\Agsm-plugin-[A-Za-z0-9_.-]+\z' -or -not $hashes.ContainsKey($name)) {
        throw "生成分发套件失败：缺少插件 $($_.id) 的已签名制品或文件名不合法。"
    }
    @{ id = $_.id; version = $_.version; file = "plugins/$name"; sha256 = $hashes[$name] }
})
if (-not $plugins.Count -or $hashes.Count -ne ($plugins.Count + 2)) {
    throw '生成分发套件失败：签名工序输出与插件清单不一致。'
}
$expected = @($innerName, $setupName) + @($plugins | ForEach-Object { Split-Path -Leaf $_.file })
foreach ($name in $expected) {
    $path = Join-Path $SignedAssets $name
    if (-not $hashes.ContainsKey($name) -or -not (Test-Path -LiteralPath $path -PathType Leaf) -or
        (Get-Sha256 $path) -cne $hashes[$name]) {
        throw "生成分发套件失败：$name 缺失或与签名后摘要不符；请重新打包。"
    }
}
$fileBundleEntry = 'web-upgrade/file-components-linux-x86_64.tar.gz'
$fileBundle = @($plugins | Where-Object { $_.id -ceq 'file.manager' })
if ($Platform -eq 'linux' -and $fileBundle.Count -ne 1) {
    throw '生成 Linux 分发套件失败：缺少唯一的已签名文件组件组合。'
}

$temp = (New-Item -ItemType Directory -Path (Join-Path ([IO.Path]::GetTempPath()) ('gsm-bundle-' + [guid]::NewGuid()))).FullName
try {
    $public = (New-Item -ItemType Directory -Path (Join-Path $temp 'distribution')).FullName
    $pluginDir = (New-Item -ItemType Directory -Path (Join-Path $public 'plugins')).FullName
    foreach ($plugin in $plugins) {
        $name = Split-Path -Leaf $plugin.file
        Copy-Item -LiteralPath (Join-Path $SignedAssets $name) -Destination $pluginDir
    }

    $agentLicense = 'LICENSE-GSM-agent.txt'
    $panelLicense = 'LICENSE-GSM-panel.txt'
    # 直接写入 Git blob 原字节，不经过检出或归档的文本转换。
    foreach ($component in @{ Repo = 'GSM-agent'; Commit = $agent; Name = $agentLicense },
                           @{ Repo = 'GSM-panel'; Commit = $panel; Name = $panelLicense }) {
        git -C (Join-Path $root $component.Repo) cat-file blob "$($component.Commit):LICENSE" > (Join-Path $temp $component.Name)
    }
    $source = 'SOURCE.txt'
    $sourceText = "Agent、Panel 与随附插件及安装入口的构建提交（需有仓库读取权限）：`nhttps://github.com/GSManagerXZ/GSM-agent/tree/$agent`nhttps://github.com/GSManagerXZ/GSM-panel/tree/$panel`n发行包不附源码归档。`n"
    [IO.File]::WriteAllText((Join-Path $temp $source), $sourceText)
    Copy-Item -LiteralPath (Join-Path $temp $agentLicense), (Join-Path $temp $source) -Destination $pluginDir

    $files = [ordered]@{}
    foreach ($name in $innerName, $setupName) { $files[$name] = Join-Path $SignedAssets $name }
    if ($Platform -eq 'linux') {
        $files[$fileBundleEntry] = Join-Path $SignedAssets (Split-Path -Leaf $fileBundle[0].file)
    }
    foreach ($name in $agentLicense, $panelLicense, $source) { $files[$name] = Join-Path $temp $name }
    $sums = foreach ($name in $files.Keys) { "$(Get-Sha256 $files[$name])  $name" }
    $files[$checksumName] = Join-Path $temp $checksumName
    [IO.File]::WriteAllText($files[$checksumName], ($sums -join "`n") + "`n")

    $suite = Join-Path $public $suiteName
    $zip = [IO.Compression.ZipFile]::Open($suite, [IO.Compression.ZipArchiveMode]::Create)
    try {
        foreach ($name in $files.Keys) {
            $null = [IO.Compression.ZipFileExtensions]::CreateEntryFromFile(
                $zip, $files[$name], $name, [IO.Compression.CompressionLevel]::NoCompression)
        }
    } finally { $zip.Dispose() }
    $zip = [IO.Compression.ZipFile]::OpenRead($suite)
    try {
        if ($zip.Entries.Count -ne $files.Count) { throw '分发套件的条目数不正确。' }
        foreach ($name in $files.Keys) {
            $entry = $zip.GetEntry($name)
            if (!$entry) { throw "分发套件缺少 $name。" }
            if ($entry.CompressedLength -ne $entry.Length) { throw "分发套件中 $name 不是原字节存储。" }
            $stream = $entry.Open()
            try {
                $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($stream)).ToLowerInvariant()
                if ($hash -cne (Get-Sha256 $files[$name])) { throw "分发套件内 $name 摘要不符。" }
            } finally { $stream.Dispose() }
        }
    } finally { $zip.Dispose() }
    [ordered]@{ platform = $Platform; arch = 'x86_64'; layoutVersion = 2; suiteSha256 = (Get-Sha256 $suite); plugins = $plugins } |
        ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $public 'inventory.json') -Encoding utf8NoBOM
    Copy-Item -LiteralPath $public -Destination $OutputDirectory -Recurse
} finally {
    Remove-Item -LiteralPath $temp -Recurse -Force
}
