# GSManager 4 构建与发布

每次标签发布都为 Windows 和 Linux x86_64 构建一份**完整离线套件**，另同步发布同批的独立插件更新包。默认把这些制品附在对应版本的 GitHub Release，不访问对象存储。完整套件包含当前版本全部支持的插件，不要求补装错过的中间版本；安装器仍只应用本次选中的组件。独立插件包适用于明确知道要更新哪一项、且现有 Agent 和依赖兼容的场景。

## 下载、升级及回退

- **GitHub（默认）**：在[对应版本的 Release](https://github.com/GSManagerXZ/GSManager4/releases) 附件栏下载平台套件或单个插件，核对 `SHA256SUMS.txt`。附件始终对应该标签，私有仓库需要读取权限；RC 仍标为预发行。
- **RainS3（可选）**：只提供一个当前版本，公开下载入口为 [Windows x86_64](https://public-files.cn-nb1.rains3.com/%E5%BC%80%E6%BA%90%E9%A1%B9%E7%9B%AE/GSManager4/latest/gsmanager-windows-x86_64.zip) 和 [Linux x86_64](https://public-files.cn-nb1.rains3.com/%E5%BC%80%E6%BA%90%E9%A1%B9%E7%9B%AE/GSManager4/latest/gsmanager-linux-x86_64.zip)。`latest/<平台>-x86_64/plugins/` 每个平台每个插件一个独立签名包，文件名不带版本。按[当前发布索引](https://public-files.cn-nb1.rains3.com/%E5%BC%80%E6%BA%90%E9%A1%B9%E7%9B%AE/GSManager4/latest/release.json)查标签、插件版本、大小和 SHA-256；`latest/RELEASE-NOTES.md` 说明本版更新。该渠道的 GitHub Release 只有发行说明，不把滚动链接当成历史版本下载；首次上传前 RainS3 链接不可用。
- **网页升级**：Panel `0.1.9` 可直接上传外层 ZIP。可只选面板或节点插件；同时选时先核对所有所选节点成功，再交接面板。Agent 本体继续单独确认。旧面板首次更新请用外层所带签名内包或本机离线入口。详见[面板使用说明](../GSM-panel/docs/usage.md#使用完整发行包升级)。
- 完整套件只解开**下载的外层 ZIP**。保留同批内层签名包和安装入口在同一目录。Windows 双击 `gsm-setup.exe`，Linux 先执行 `sha256sum --check SHA256SUMS-linux-x86_64.txt`，再执行 `bash ./gsm-setup.sh`（按提示提供系统权限）。Linux 受管安装需 systemd，当前构建基线为 Ubuntu 22.04、glibc 2.35。内层 Windows 是 `.zip`、Linux 是 `.tar.gz`，不需要再解包。
- 先备份面板数据与游戏存档，确认在途任务，再选「从离线包安装 / 更新组件」，勾选要更新的已装面板、Agent 或插件，不必逐个下载插件包。原有插件启用状态与配置按正常更新规则保留。仅更新插件时，使用同平台的签名单包与同批安装入口，或在允许网页升级的部署中按「设置 → 升级/安装插件」上传；标准部署仍只允许使用包含兼容核心的离线覆盖。Linux `file.manager` 单包含静态特权执行器，现有远程特权授权和精确包摘要要求不变。
- 更新前留存正在使用的兼容套件；不会在 RainS3 留旧包。回退时用自己留存的该批安装入口和签名包选择回退目标。不卸载或手工删除现有服务、配置和存档；如果旧版不兼容数据库或运行状态，按该次发行说明恢复备份或先处理依赖。

## HPC 全量编译

仅在负责人明确要求 HPC 时使用。昆山工程根为 `~/Code/GSManager4`，包含独立的 `GSM-agent`、`GSM-panel` 检出、[构建脚本目录](../hpc/)、`cache/` 和 `dist/`。主入口是 `hpc/build.sh`，不在登录节点构建。这里约定的是 GitHub **附件规格**，不是 GitHub 运行器：Linux x86_64 用昆山 glibc 2.33，Windows x86_64 用 MinGW-w64（非 MSVC）。不会触发 Actions、打标签或发布。

1. 每批（含重试）先在昆山登录端运行 `bash "$HOME/Code/GSManager4/hpc/build.sh" --check-inputs`，只做源码准备，不编译。入口用已配置的只读 SSH 别名 `gh-scnet-gsm-agent`、`gh-scnet-gsm-panel` 从 GitHub 的 `GSManagerXZ` 两仓拉取 `main`，再查询远端确认提交。按最后一行将 `GSM_EXPECTED_AGENT`、`GSM_EXPECTED_PANEL` 两个完整提交号写入本次审批命令并导出，不执行脚本输出的文本。核查两仓变更，未确认的代码不得签名。工程根 `build.inputs` 只保留一行受信 Ed25519 原始公钥（64 位小写十六进制，ASCII、LF），不再锁定旧提交。
2. 昆山账号的所有者签名文件在工程外 `~/.gsmanager-signing/owner-release.pk8`，私有目录 `0700`、普通文件 `0600`，均须归当前用户，禁止链接。不得把密钥内容放入脚本、提交命令、日志、缓存或交付物。只允许审核过的源码与依赖在有签名权限的账号下构建；无密钥、权限错误或公钥不匹配时停止，不生成替代身份。
3. `cache/roots.pem` 是公开 CA 集，`cache/cargo.tar` 为 Cargo registry 下的 `index` 和 `cache`，`cache/windows-crates.tar` 为按锁文件校验过的 Windows 增量 crate，`cache/go.tar` 为 Go 模块缓存 `cache` 下的 `download`。首次准备或换工具链时核实缓存来源与摘要；[工具锁](../hpc/tools.lock)固定工具链及国内下载地址。即使缓存齐备，作业仍须联网拉取代码。只在获批的提交命令中按 SCNet 规则为拉取和下载子进程提供 `online` Bash 函数；Git 使用 SSH，需验证计算节点到 GitHub 的 SSH 通路，不能仅凭 HTTP 代理可用判定成功。计算节点本地临时盘至少留 16 GiB。
4. 按 SCNet 规则核实 `whichpartition`，使用昆山 `kshctest` 单节点、`glibc_version: "2.33"` 和 `exclusive: true`（可能整节点计费），建议 16 核、32 GiB，时限依据实测选择。每次在 `~/scnet-hpc-jobs` 下新建独立 `0700` 目录，预检绑定脚本、工具锁、配置及种子缓存摘要。作业在定义 `online` 的同一 Bash 中调用 `. "$HOME/Code/GSManager4/hpc/build.sh"`，再次拉取并核对两仓最新提交。失败、分支变化或与审批不符时停止，重新执行第 1 步；不允许用旧缓存继续。成功后只用这两个提交执行 `git archive`，不合并、不重置工作树、不中途换版本。双平台共用这一快照，在作业日志和 `SOURCE.txt` 记录两仓来源。签名和编译阶段离线。
5. 成功验包后覆盖 `dist/latest/` 下同路径的同名文件，不清空目录；不同名的旧文件不算本批制品。根目录保留两份完整 ZIP、`LICENSE-GSM-agent.txt`、`SOURCE.txt` 和 `SHA256SUMS.txt`，签名插件单包按平台放在 `plugins/linux-x86_64/` 和 `plugins/windows-x86_64/`。发布和取回共用 `dist/.latest.lock`：取回时持共享锁，校对清单自身摘要与对应成功作业日志一致，从清单取文件，并执行 `sha256sum -c SHA256SUMS.txt`。例如，从工程根用 `flock -s dist/.latest.lock bash -c 'cd dist/latest && sha256sum -c SHA256SUMS.txt'` 验证当前批次。若切换中途失败，不能把旧清单或部分更新当作新交付。正式 GitHub Release 的附件仍然平铺。
6. Linux 文件组合含静态执行器，同一签名组合原件嵌入外包并绑定到重建的安装入口。脚本调用项目签名工具和面板 `TestBuiltDistribution` 核对两套包；取回后仍须在 Windows 核对交叉产物 `release-info`、协议描述符、签名和依赖。不得把静态校验当作安装实测。失败看对应作业日志，不以临时目录、旧批次或本机补包代替。

## 首次配置

1. 在主仓设置 `release-signing`：保留 `main` 的 Branch 规则，增加受信标签的 Tag 规则（首发建议精确匹配 `v4.0.0-rc.1`；后续按发布计划放行）。变量 `GSM_RELEASE_PUBLIC_KEY_HEX` 是现有所有者 Ed25519 原始公钥（64 位十六进制）；Secret `GSM_RELEASE_SIGNING_KEY_BASE64` 是同一所有者的 PKCS#8 DER 私钥的单行 Base64。Base64 不是加密，不能将其写入源码或日志。构建需要 `GSM_SUBMODULE_READ_TOKEN` 时，只授予读取相应私有仓库的权限。
2. 主仓 Actions 仓库变量 `GSM_RELEASE_DESTINATION` 留空或设为 `github` 时，标签构建只发布 GitHub Release；设为 `rains3` 才启用原对象存储流程，两个渠道不会同时写入。只在启用 RainS3 时需要 `release-publishing` 环境，且只放行受信标签。保留环境 Secrets `GSM_S3_ACCESS_KEY_ID`、`GSM_S3_SECRET_ACCESS_KEY`、变量 `GSM_S3_REGION=rainyun`（参见[雨云 SDK 示例](https://www.rainyun.com/docs/products/ros/practice/nodejs)）。为发布身份授予 `public-files` 桶下 `开源项目/GSManager4/latest/` 的读写权限，不授予删除或其他前缀权限。签名 `HEAD` 应对缺失键返回 404；生产首发前在隔离前缀验证 `If-None-Match: *` 和 `If-Match` 能拒绝冲突，不用无条件写代替。推送发行标签的权限只给负责发布的人，禁止移动和删除已发布标签。
3. 工作流按锁定的精确提交构建，不检测匿名源码可见性，也不上传源码归档。`SOURCE.txt` 和 RainS3 索引的 `agentSourceUrl` 只标明构建来源，可能需仓库权限。分发授权、第三方许可和随包声明由发行负责人按实际授权处理；签名不代替许可核验。
4. RainS3 如启用对象版本化，应按发行前缀为非当前版本配置生命周期。恢复自动发布前核对任何手动写入的 `latest/` 对象，包括索引、精确键、摘要及 `gsm-tag` 元数据；不要用无条件覆盖或批量删除解决冲突。

## 发起一次发行

1. 按[主仓发行规则](../AGENTS.md#四编译交付实测按需)确定上一成功发行的基线。对比主仓和所锁定组件的提交：`git log <上一标签>..<候选提交>`、`git diff --submodule=log <上一标签> <候选提交>`，再分别到组件仓检查旧新指针间的 `git log` 和文件差异。记录受影响插件 ID、平台、依赖、版本、退役以及升级注意事项。首次发行核实锁定版本的实际能力；预发行不得截断下一正式版的变更范围。
2. 准备 UTF-8 中文发行说明，至少有 `## 本次更新` 和 `## 如何更新` 两节。列清用户可见变更、对应组件或插件、应更新的目标及平台；写明完整包覆盖步骤、插件单包适用条件、备份、是否重启及可行的回退方法。不能用自动生成的提交列表替代。与负责人核对范围、锁定提交、发布标签、制品，以及将自动触发的主仓「打包 GSManager 4」工作流。
3. 将工作流及锁定指针先推到 `main`。获准后在该提交创建附注标签，保留说明的 Markdown 标题，例如 `git tag --annotate --cleanup=verbatim --file /path/to/release-notes.md v4.0.0-rc.1 <已确认提交>`，再 `git push origin refs/tags/v4.0.0-rc.1`。正式版标签格式为 `vMAJOR.MINOR.PATCH`，预发行用 `vMAJOR.MINOR.PATCH-rc.N`。不要预先创建 GitHub Release，也不要批量推送发布标签。
4. 「打包 GSManager 4」校验标签、锁定提交和同批双平台制品。默认先创建 GitHub Release 草稿，附件大小和 SHA-256 全部匹配后才发布；RainS3 渠道则先上传、回读公网制品和索引，再创建 GitHub 说明页。Git 标签不改写组件各自的版本。
5. 手动选择 `main` 并留空 `release_from_run` 只构建 Actions Artifacts。经批准补发 GitHub 附件时，填原标签构建的 Actions 运行 ID，例如 `gh workflow run package-release.yml --ref main -f release_from_run=<运行ID>`。要求原标签预检及两平台打包成功、原制品仍在、标签未变。补发不会重编、不会推标签、不会访问 RainS3，也不会覆盖不同内容的同标签附件。
6. 发布失败先查原运行和线上对象，禁止移动标签、覆盖同标签不同字节，或用旧版本覆盖 RainS3 新版本。RainS3 多个对象不能原子切换；下载摘要与索引不符时不要安装。在 RainS3 模式下经批准重跑失败任务须复用同批制品；手动上传后先核对对象，再决定是否恢复自动发布。

**签名与封套：** 外层 ZIP 不是签名主体；签名内包按 ZIP Store 保留原字节。Linux 外层另在 `web-upgrade/file-components-linux-x86_64.tar.gz` 中保留同批签名 `file.manager` 独立包的原件（包含执行器），不另发附件。签名后从组合原件取得 SHA-256，只重建使用该摘要及发行公钥的 Linux 安装入口，不把私钥带入重编；脚本重新核对入口和套件摘要。旧套件没有此组合仍兼容补发；不能把其他批次组合放入当前套件或在网页写入节点信任。
