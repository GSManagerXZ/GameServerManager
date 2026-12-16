$ErrorActionPreference = 'Stop'
$root = (New-Item -ItemType Directory -Path (Join-Path ([IO.Path]::GetTempPath()) ('gsm-bundle-test-' + [guid]::NewGuid()))).FullName
try {
    $build = Join-Path $root 'build'
    $payload = (New-Item -ItemType Directory -Path (Join-Path $build 'releases/release-fixture/payload') -Force).FullName
    $signed = (New-Item -ItemType Directory -Path (Join-Path $root 'signed')).FullName
    $output = Join-Path $root 'distribution'
    # 模拟跳过中间发行：demo.echo 在中间版本变为 0.2.0，目标版本未再变更。
    # 这里仅验证封套边界，签名归档有效性由上游打包工序核验。
    $expected = @(
        @{ kind = 'plugin'; id = 'demo.echo'; version = '0.2.0' },
        @{ kind = 'plugin'; id = 'demo.identity'; version = '0.3.0' }
    )
    @{ formatVersion = 3; os = 'linux'; arch = 'x86_64'; components = $expected } |
        ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $payload 'release-manifest.json') -Encoding utf8NoBOM
    $checks = 'SHA256SUMS-linux-x86_64.txt'
    $inner = 'gsmanager-linux-x86_64.tar.gz'
    $echo = 'gsm-plugin-demo.echo-0.2.0-linux-x86_64.tar.gz'
    $inputs = [ordered]@{
        $inner = '目标版本的完整签名归档夹具（含更新后的两个插件）'
        'gsm-setup.sh' = '安装入口夹具'
        $echo = '中间版修订的插件夹具'
        'gsm-plugin-demo.identity-0.3.0-linux-x86_64.tar.gz' = '目标版修订的插件夹具'
    }
    $lines = foreach ($name in $inputs.Keys) {
        $file = Join-Path $signed $name
        [IO.File]::WriteAllText($file, $inputs[$name])
        "$((Get-FileHash -LiteralPath $file).Hash.ToLowerInvariant())  $name"
    }
    [IO.File]::WriteAllText((Join-Path $signed $checks), ($lines -join "`n") + "`n")
    & (Join-Path $PSScriptRoot 'bundle-distribution.ps1') -Platform linux -BuildRoot $build -SignedAssets $signed -OutputDirectory $output
    $inventory = Get-Content -LiteralPath (Join-Path $output 'inventory.json') -Raw | ConvertFrom-Json
    if ($inventory.plugins.Count -ne 2 -or $inventory.plugins[0].id -cne 'demo.echo' -or $inventory.plugins[0].version -cne '0.2.0' -or
        [IO.File]::ReadAllText((Join-Path $output "plugins/$echo")) -cne $inputs[$echo]) {
        throw '跳版回归失败：中间版本已更新的插件没有随目标版本正确提供。'
    }
    $zip = [IO.Compression.ZipFile]::OpenRead((Join-Path $output 'gsmanager-linux-x86_64.zip'))
    try {
        if (-not $zip.GetEntry($inner) -or -not $zip.GetEntry($checks) -or $zip.GetEntry($echo)) {
            throw '外层套件应保留原内层包和摘要，不应附带独立插件包。'
        }
    } finally { $zip.Dispose() }
    [IO.File]::AppendAllText((Join-Path $signed $echo), '模拟损坏')
    $badOutput = Join-Path $root 'failed'
    try {
        & (Join-Path $PSScriptRoot 'bundle-distribution.ps1') -Platform linux -BuildRoot $build -SignedAssets $signed -OutputDirectory $badOutput
        throw '损坏插件未被拒绝。'
    } catch {
        if ($_.Exception.Message -notlike '*摘要不符*' -or (Test-Path -LiteralPath $badOutput)) { throw }
    }
    '分发套件跳版覆盖与损坏检测回归通过。'
} finally {
    Remove-Item -LiteralPath $root -Recurse -Force
}
