# GitHub 构建与发布

[主仓工作流](../.github/workflows/package-release.yml)按所选分支或 Release 标签**锁定的 Git 子模块提交**构建，不追踪子仓最新分支。合入工作流时请同时提交两个子模块指针：目前子仓已推送 Agent `8d761a8`、Panel `84dc34f`，分别包含发行签名所需的 Agent `2c7aaf6`、Panel `2fd28fc`。发布标签必须指向包含工作流和兼容子模块指针的主仓提交；标签不会改写包内各组件的版本。

## 首次配置

1. 在主仓 **Settings → Environments** 创建 `release-signing`，只允许可信的默认分支和受保护的发行标签使用，按团队权限设置审批。手动构建也会用正式签名身份，不要给任意分支开放该环境。
2. 为该环境配置变量 `GSM_RELEASE_PUBLIC_KEY_HEX`：现有所有者 Ed25519 原始公钥，64 位十六进制，即 `trust.hex` 中的一行。环境 Secret `GSM_RELEASE_SIGNING_KEY_BASE64` 是**同一所有者**的 PKCS#8 DER 私钥文件经 Base64 编码后的单行文本。Base64 不是加密；只在可信电脑编码并录入该 Secret，不用新的密钥替换既有节点信任的身份，不把私钥放进源码、日志或附件。工作流只把私钥提供给签名步骤，错误密钥不会产出可发布制品。
3. 若组件仓库未公开，在同一环境配置可读取主仓与两个子仓的 `GSM_SUBMODULE_READ_TOKEN`（对这三个仓库的 `Contents: Read-only` 即可）；默认工作流令牌通常读不到其他私有仓库。Release 上传只用主仓内置令牌，构建任务没有写发布的权限。

## 触发与下载

| 触发方式 | 从哪里下载 |
| --- | --- |
| 手动 | [Actions → 打包 GSManager 4](https://github.com/GSManagerXZ/GSManager4/actions/workflows/package-release.yml) → **Run workflow**。完成后在该次运行的 **Artifacts** 下载 `gsmanager-windows-x86_64` 或 `gsmanager-linux-x86_64`。需要登录并在仓库的制品保留期限内下载。 |
| Release | 发布 Release 时运行（普通版、预发行版均可，草稿尚不运行）。两个平台全部构建、签名成功后，在该版的 **Assets** 下载；工作流不会创建或覆盖 Release。若仓库启用了不可变 Release，发布后不能追加资产；请改为在草稿阶段使用手动构建的制品，全部附加后再发布。 |

首次安装从同一批次、同一平台取以下两件文件，放进同一个目录，**不解开内层安装归档**（从 Actions 下载时只解开外层 Artifacts ZIP）。

| 平台 | 完整离线包 | 安装入口 |
| --- | --- | --- |
| Windows x86_64 | `gsmanager-windows-x86_64.zip` | 双击 `gsm-setup.exe` |
| Linux x86_64 | `gsmanager-linux-x86_64.tar.gz` | `bash gsm-setup.sh`；使用 Ubuntu 22.04 构建基线（glibc 2.35），受管安装需要 systemd。 |

安装器可以只装 Agent、只装 Panel 或两者一起装；完整包内含该平台支持的插件，不改变安装菜单默认勾选。另附 `gsm-plugin-<插件ID>-<版本>-<平台>-x86_64` 更新包（Windows `.zip`、Linux `.tar.gz`）。可上传到 Panel 的「设置 → 升级/安装插件」，也可与同批入口放在一起做本机离线更新。Linux 的 `file.manager` 包含配套的特权文件执行器；现有远程特权更新仍要求节点授权和预登记的精确包摘要，不因 CI 签名自动放开，可用本机安装入口更新。回退使用通过同一信任策略的上一兼容包，不需要卸载 Agent 或清理游戏数据。

每个平台附一份 `SHA256SUMS-<平台>-x86_64.txt`。打包器会核对发行签名和归档载荷，并按构建清单核对独立插件包的覆盖范围；如缺插件、缺安装入口或签名失败，不会上传该平台制品。若 Release 上传中途失败，已上传资产不会被覆盖，可从同一次运行的 Artifacts 补传缺失文件。工作流缓存 Cargo 构建依赖、Go 模块及构建缓存和 npm 下载，不缓存私钥或已签制品。

## 当前验证

工作流通过 `actionlint`。在隔离构建目录使用临时测试密钥，为 Windows、Linux x86_64 各构建了一套 Agent/Panel 完整包及同批入口，并分别核验 10、11 个独立插件包和对应 SHA-256。Linux 文件管理包已核对两个组成组件及特权执行器的静态链接。没有联网部署、运行安装器或执行 GitHub Release 上传；正式制品由合入并配置签名环境后的 GitHub Actions 运行提供。
