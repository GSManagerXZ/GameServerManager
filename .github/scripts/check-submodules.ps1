# 只读同一次提交的 Git 树和配置，不初始化子模块，也不访问子仓。
param([string]$Revision = 'HEAD')

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true

$commit = git rev-parse --verify --end-of-options "${Revision}^{commit}"
$links = @(git -c core.quotePath=false ls-tree -r $commit | ForEach-Object {
    if ($_ -cmatch '^160000 commit [0-9a-f]+\t(.+)$') { $Matches[1] }
})

# 由 Git 解析配置。子模块名称不必与检出路径相同。
$modules = [System.Collections.Generic.Dictionary[string,hashtable]]::new()
$entries = git config --blob "${commit}:.gitmodules" --get-regexp '^submodule\..+\.(path|url)$'
foreach ($entry in $entries) {
    if ($entry -cnotmatch '^submodule\.(.+)\.(path|url) (.*)$') {
        throw '.gitmodules 中存在无效的 path 或 url。'
    }
    $name, $key, $value = $Matches[1], $Matches[2], $Matches[3]
    if (!$modules.ContainsKey($name)) { $modules[$name] = @{} }
    if ($modules[$name].ContainsKey($key) -or [string]::IsNullOrWhiteSpace($value)) {
        throw ".gitmodules 中 $name 的 $key 重复或为空。"
    }
    $modules[$name][$key] = $value
}

[string[]]$paths = foreach ($item in $modules.GetEnumerator()) {
    if (!$item.Value.path -or !$item.Value.url) {
        throw ".gitmodules 中 $($item.Key) 缺少 path 或 url。"
    }
    $item.Value.path
}
foreach ($path in $links) {
    if (@($paths -ceq $path).Count -ne 1) {
        throw "子模块 $path 必须在 .gitmodules 中恰好配置一次。"
    }
}
# 发行打包必须同时锁定这两个组件，即使配置与指针一起被误删也应报错。
foreach ($path in $paths + @('GSM-agent', 'GSM-panel')) {
    if ($links -cnotcontains $path) {
        throw "主仓未锁定子模块 $path 的提交。"
    }
}
Write-Host "已核对 $($links.Count) 个子模块的路径与 URL 配置。"
