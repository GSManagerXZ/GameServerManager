param(
    [Parameter(Mandatory)] [string] $Tool,
    [Parameter(Mandatory)] [string] $SignedAssets
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
$bundles = @(Get-ChildItem -LiteralPath $SignedAssets -File -Filter 'gsm-plugin-file.manager-*-linux-x86_64.tar.gz')
if ($bundles.Count -ne 1 -or $bundles[0].Length -le 0 -or $bundles[0].LinkType) {
    throw '重建安装入口失败：没有找到唯一的已签名 Linux 文件组合。'
}
$sums = Join-Path $SignedAssets 'SHA256SUMS-linux-x86_64.txt'
$lines = @(Get-Content -LiteralPath $sums)
$digest = (Get-FileHash -LiteralPath $bundles[0].FullName).Hash.ToLowerInvariant()
if (@($lines | Where-Object { $_ -ceq "$digest  $($bundles[0].Name)" }).Count -ne 1) {
    throw '重建安装入口失败：Linux 文件组合与签名后摘要不符。'
}
$setupName = 'gsm-setup.sh'
$setup = Join-Path $SignedAssets $setupName
$oldDigest = (Get-FileHash -LiteralPath $setup).Hash.ToLowerInvariant()
$oldLine = "$oldDigest  $setupName"
if (@($lines | Where-Object { $_ -ceq $oldLine }).Count -ne 1) {
    throw '重建安装入口失败：原安装入口与签名工序的摘要不符。'
}
$temp = (New-Item -ItemType Directory -Path (Join-Path ([IO.Path]::GetTempPath()) ('gsm-setup-' + [guid]::NewGuid()))).FullName
try {
    $env:GSM_TRUSTED_FILE_BUNDLE_SHA256 = $digest
    & $Tool --workspace (Join-Path $root 'GSM-agent') --linux-setup-only $temp
    $newSetup = Join-Path $temp $setupName
    $newDigest = (Get-FileHash -LiteralPath $newSetup).Hash.ToLowerInvariant()
    if ($oldDigest -ceq $newDigest) { throw '重建安装入口失败：输出仍是旧构建。' }
    Copy-Item -LiteralPath $newSetup -Destination $setup
    $lines = $lines | ForEach-Object { if ($_ -ceq $oldLine) { "$newDigest  $setupName" } else { $_ } }
    [IO.File]::WriteAllText((Get-Item -LiteralPath $sums).FullName, ($lines -join "`n") + "`n")
} finally {
    $env:GSM_TRUSTED_FILE_BUNDLE_SHA256 = $null
    Remove-Item -LiteralPath $temp -Recurse -Force
}
