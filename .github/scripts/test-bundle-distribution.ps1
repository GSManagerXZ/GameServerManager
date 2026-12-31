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
        @{ kind = 'plugin'; id = 'demo.identity'; version = '0.3.0' },
        @{ kind = 'plugin'; id = 'file.manager'; version = '0.1.0' }
    )
    @{ formatVersion = 3; os = 'linux'; arch = 'x86_64'; components = $expected } |
        ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $payload 'release-manifest.json') -Encoding utf8NoBOM
    $checks = 'SHA256SUMS-linux-x86_64.txt'
    $inner = 'gsmanager-linux-x86_64.tar.gz'
    $echo = 'gsm-plugin-demo.echo-0.2.0-linux-x86_64.tar.gz'
    $combo = 'gsm-plugin-file.manager-0.1.0-linux-x86_64.tar.gz'
    $inputs = [ordered]@{
        $inner = '目标版本的完整签名归档夹具（含更新后的两个插件）'
        'gsm-setup.sh' = '安装入口夹具'
        $echo = '中间版修订的插件夹具'
        $combo = '签名文件组合原字节夹具'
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
    if ($inventory.layoutVersion -ne 2 -or $inventory.plugins.Count -ne 3 -or $inventory.plugins[0].id -cne 'demo.echo' -or $inventory.plugins[0].version -cne '0.2.0' -or
        [IO.File]::ReadAllText((Join-Path $output "plugins/$echo")) -cne $inputs[$echo]) {
        throw '跳版回归失败：中间版本已更新的插件没有随目标版本正确提供。'
    }
    $zip = [IO.Compression.ZipFile]::OpenRead((Join-Path $output 'gsmanager-linux-x86_64.zip'))
    try {
        $entry = $zip.GetEntry('web-upgrade/file-components-linux-x86_64.tar.gz')
        if (-not $zip.GetEntry($inner) -or -not $zip.GetEntry($checks) -or $zip.GetEntry($echo) -or $zip.GetEntry($combo) -or
            -not $entry -or $entry.Length -ne $entry.CompressedLength) {
            throw '外层套件须保留签名内包、摘要和固定子目录的未压缩文件组合；不附带其它独立插件包。'
        }
        $sourceEntry = $zip.GetEntry('SOURCE.txt')
        if (-not $sourceEntry) { throw '外层套件缺少 SOURCE.txt。' }
        $reader = [IO.StreamReader]::new($sourceEntry.Open())
        try { $sourceText = $reader.ReadToEnd() } finally { $reader.Dispose() }
        if ($sourceText -notmatch 'GSM-agent/tree/[0-9a-f]{40}' -or $sourceText -notmatch 'GSM-panel/tree/[0-9a-f]{40}') {
            throw 'SOURCE.txt 未记录 Agent 与 Panel 的构建提交。'
        }
        foreach ($component in 'GSM-agent', 'GSM-panel') {
            $repo = Join-Path $PSScriptRoot "../../$component"
            $licenseName = "LICENSE-$component.txt"
            $licensePath = Join-Path $root $licenseName
            [IO.Compression.ZipFileExtensions]::ExtractToFile($zip.GetEntry($licenseName), $licensePath)
            $blob = git -C $repo rev-parse HEAD:LICENSE
            if ((git -C $repo hash-object --no-filters -- $licensePath) -cne $blob) {
                throw "$licenseName 未保留组件提交中的许可证原字节。"
            }
            if ($component -ceq 'GSM-agent' -and
                (git -C $repo hash-object --no-filters -- (Join-Path $output "plugins/$licenseName")) -cne $blob) {
                throw '独立插件目录中的许可证不是组件提交的原字节。'
            }
        }
        $stream = $entry.Open()
        try {
            $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($stream)).ToLowerInvariant()
            if ($hash -cne (Get-FileHash -LiteralPath (Join-Path $signed $combo)).Hash.ToLowerInvariant()) {
                throw '嵌入文件组合不是已签名独立包的原字节。'
            }
        } finally { $stream.Dispose() }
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
