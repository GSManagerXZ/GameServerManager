# GSManager 4 构建与发布

GitHub Actions 和昆山 HPC 从标签锁定的同一源码独立构建 Windows、Linux x86_64 发行套件和独立插件更新包。Actions 把自己的制品挂到原 GitHub Release，不读写 RainS3；昆山以独立上传作业把自己的制品上传到 RainS3。两端构建环境不同，文件不必逐字节相同，校验文件与安装入口请在同一来源下载。完整套件包含该版本全部支持的插件，安装器仍只应用本次选中的组件。

## 下载、升级及回退

- **GitHub**：在[对应版本的 Release](https://github.com/GSManagerXZ/GameServerManager/releases) 附件栏下载平台套件或单个插件，核对 `SHA256SUMS.txt`。稳定标签未完成上传时仍标为预发行；RC 始终是预发行。迁移保留的历史标签不代表已经发布附件。
- **RainS3**：滚动路径只提供当前版本，不是历史附件。下载 [Windows x86_64](https://public-files.cn-nb1.rains3.com/%E5%BC%80%E6%BA%90%E9%A1%B9%E7%9B%AE/GSManager4/latest/gsmanager-windows-x86_64.zip) 或 [Linux x86_64](https://public-files.cn-nb1.rains3.com/%E5%BC%80%E6%BA%90%E9%A1%B9%E7%9B%AE/GSManager4/latest/gsmanager-linux-x86_64.zip)，先核对[当前发布索引](https://public-files.cn-nb1.rains3.com/%E5%BC%80%E6%BA%90%E9%A1%B9%E7%9B%AE/GSManager4/latest/release.json)中的标签（可能是 RC）、大小及 SHA-256。链接在首批上传前不可用；更新中发现摘要不符不要安装。
- **网页升级**：Panel `0.1.9` 可直接上传外层 ZIP。可只选面板或节点插件；同时选时先核对所有所选节点成功，再交接面板。Agent 本体继续单独确认。旧面板首次更新请用外层所带签名内包或本机离线入口。详见[更新公开文档](../GSM-Docs/docs-deploy/update/index.mdx)。
- 完整套件只解开**下载的外层 ZIP**。保留同批内层签名包和安装入口在同一目录。Windows 双击 `gsm-setup.exe`，Linux 先执行 `sha256sum --check SHA256SUMS-linux-x86_64.txt`，再执行 `bash ./gsm-setup.sh`（按提示提供系统权限）。Linux 受管安装需 systemd；昆山与 Actions 使用各自的构建环境。内层 Windows 是 `.zip`、Linux 是 `.tar.gz`，不需要再解包。
- 先备份面板数据与游戏存档，确认在途任务，再选「从离线包安装 / 更新组件」，勾选要更新的已装面板、Agent 或插件，不必逐个下载插件包。原有插件启用状态与配置按正常更新规则保留。仅更新插件时，使用同平台的签名单包与同批安装入口，或在允许网页升级的部署中按「设置 → 升级/安装插件」上传；标准部署仍只允许使用包含兼容核心的离线覆盖。Linux `file.manager` 单包含静态特权执行器，现有远程特权授权和精确包摘要要求不变。
- 更新前留存正在使用的兼容套件；不会在 RainS3 留旧包。回退时用自己留存的该批安装入口和签名包选择回退目标。不卸载或手工删除现有服务、配置和存档；如果旧版不兼容数据库或运行状态，按该次发行说明恢复备份或先处理依赖。

## HPC 全量编译

昆山工程根为 `~/Code/GSManager4`，包含独立的 `GSM-agent`、`GSM-panel` 检出、[构建脚本目录](../hpc/)、`cache/` 和 `dist/`。登录节点准备输入并提交，计算节点离线编译：Linux x86_64 用昆山 glibc 2.33，Windows x86_64 用 MinGW-w64（非 MSVC）。普通 `full` 不上传；`release` 另提交同批制品的 RainS3 上传作业，不打标签、不修改 GitHub Release。

### 本人在登录节点手动提交

简明操作与异常处理见 [GSManager 公开文档：在昆山全量构建](../GSM-Docs/docs-agent/packaging-and-release.mdx#在昆山全量构建)。

```bash
cd "$HOME/Code/GSManager4/hpc"
./submit.sh                                       # 菜单，回车默认双平台全量
./submit.sh full                                  # 默认 dist/latest
./submit.sh full --output rc1                     # dist/rc1
./submit.sh --list-plugins                        # 从最新源码列出插件 ID、版本、平台
./submit.sh plugins file.manager,network.egress    # 只交付选中的签名插件单包
./submit.sh plugins process.docker --platform linux
./submit.sh agent                                 # 仅 Agent 核心与安装入口
./submit.sh panel --platform windows              # 仅面板与安装入口
./submit.sh full --dry-run                        # 本地参数预览，不联网，不检查插件目录
./submit.sh full --prepare-only                   # 拉取、补齐缓存和离线预检，不提交
./submit.sh release <新标签>                      # 备料前创建两份作业，确认后解除编译保留并退出
./submit.sh --resume-release <原绝对作业目录>        # 查看原上传作业；确认可补提时只重提上传
```

所有构建方式支持 `--platform both|linux|windows` 和 `--output 名称`。名称限 1–64 个英文字母、数字、点、下划线或短横线，以字母或数字开头。默认双平台按清单取支持的目标，例如 `process.docker` 仅构建 Linux；显式要求不支持的平台会报错。按 ID 构建不会把运行时依赖插件一起打包，请自行确认已装版本。Linux `file.manager` 单包含静态执行器，独立更新不会重新绑定旧套件的安装入口；需要整套文件组合升级时用全量包。

1. 首次部署保证工程、缓存和输出根目录仅本人可读写。登录端需要 Bash 4.2+、Perl（JSON::PP、Digest::SHA）、Git 和 Slurm 客户端。手动入口用匿名 HTTPS 访问公开主仓 `GSManagerXZ/GameServerManager` 及两组件仓，不再依赖 SSH 别名或 GitHub Deploy Key。登录端经当前账号私有 `~/.config/proxy-url`（普通文件、本人所有、`0600`、单行以 LF 结尾）联网，也可从会话的 `GSM_LOGIN_PROXY` 提供代理；保留 TLS 校验，代理失败不直连。
2. 普通构建拉取两仓 `main` 并核实尖端，`release` 核实主仓标签、主仓提交和两个子模块提交，均按 SHA 导出不改工作树。**全量入口在固定源码后、准备依赖前用 `sbatch --hold` 创建保留作业并打印原作业号**，期间不占计算节点，也不保证优先调度。`release` 在同一阶段再创建上传作业并打印编号：同队列，单节点 1 核、1 GiB、1 小时，非独占、不指定 glibc，以 `afterok` 依赖原编译作业。依赖按锁文件补齐，已验证的工具与归档由硬链接固定；排队期间不追新，计算节点不联网补包。其他构建模式仍是确认后才提交；`--prepare-only` 只预热，不创建作业。
3. 检查源码、目标目录和资源后输入 `yes`，全量入口只解除原编译作业的保留，不再创建作业。编译继续使用昆山 `kshctest`，单节点 16 核、32 GiB、30 分钟，glibc 2.33 独占，可能按整节点计费。确认前若备料失败、输入非 `yes` 或收到可捕获的中断，脚本按已知编号请求取消原编译作业，上传因依赖失效由 Slurm 取消。登录端收到释放回执即退出，无需保持连接。原目录保存 `slurm.receipt`、`upload.receipt`；用提示的作业号查看 `build.log` 和 `upload-<上传作业号>.log`，回执不明时按作业名和历史核查，勿直接重提。
4. 编译作业验证输入清单，在计算节点临时盘构建；双平台的原生和交叉 Rust 任务各限 8 核，结束后签名与验包。上传只对原作业留存的批次核验并上传，不从 `dist/latest` 取包；依赖失败时不启动上传。登录端断开后可按原作业号查进度。需要恢复时用 `--resume-release`：仅原编译已确认 `COMPLETED` 且退出码为 `0:0`、上传尚未尝试提交或已确认失败时补提；若上传回执不明必须先查队列与历史。旧入口提交的作业须用原版本恢复。仅 Windows 交付也需要宿主签名工具及部分原生元数据；准备、排队与计算阶段的计时可能重叠，不能直接相加。
5. 完整套件 `gsmanager-<平台>-x86_64.zip`、独立 `gsm-agent-<平台>-x86_64.zip` 与 `gsm-panel-<平台>-x86_64.zip` 在输出根目录，解开外层后使用同目录安装入口。独立插件在 `plugins/<平台>-x86_64/`。同名覆盖，不清目录。双平台全量刷新本批清单；局部构建合并有效清单，`SOURCE.txt` 记录每个文件的双仓 SHA，作业目录的 `batch.sha256` 和 `batch.sources` 单列本次输入与输出（输出目录的来源文件合并后摘要会变化）。旧版不同名插件保留在盘上但不再列为当前版本。更新单包不改变既有完整 ZIP。
6. 从工程根用 `flock -s dist/.latest.lock bash -c 'test ! -e dist/.latest.updating && cd dist/latest && sha256sum --strict -c SHA256SUMS.txt'` 核对；自定义输出时三处 `latest` 一起换。发布前先备份将覆盖的文件，失败自动回滚；若异常中断遗留 `.名称.updating`，停止取包和再发布，按标记中的暂存路径、更新清单及 `backup/` 核实恢复旧批次，验证完整后再解除标记。正常更新前自行留存需长期回退的版本。

**验证范围（2026-12-18）：** 昆山登录端已验证两仓通过代理拉取、坏代理拒绝直连、双平台全量与 Linux `process.docker` 独立依赖预检、离线快照摘要和缓存复用。以 Agent `11e71d6`、Panel `89ebe4f` 为例，命中全量缓存的一次准备为 28 秒，其中拉取与导出 14 秒、依赖阶段 8 秒，其余为输入校验等。上次老流程作业 `131841534` 计算耗时 567 秒；两者不是同一阶段，不能据此估算提速。已用隔离夹具验证提交回执、并发发布和失败回滚，用临时测试密钥核验两种插件归档。新入口未实际提交作业，计算端全流程、实际提速和安装均待验证。

### DSH 代提全量作业（原有双次拉取流程）

1. 每批（含重试）先在昆山登录端运行 `bash "$HOME/Code/GSManager4/hpc/build.sh" --check-inputs`，只做源码准备，不编译。入口用已配置的只读 SSH 别名 `gh-scnet-gsm-agent`、`gh-scnet-gsm-panel` 从 GitHub 的 `GSManagerXZ` 两仓拉取 `main`，再查询远端确认提交。按最后一行将 `GSM_EXPECTED_AGENT`、`GSM_EXPECTED_PANEL` 两个完整提交号写入本次审批命令并导出，不执行脚本输出的文本。核查两仓变更，未确认的代码不得签名。工程根 `build.inputs` 只保留一行受信 Ed25519 原始公钥（64 位小写十六进制，ASCII、LF），不再锁定旧提交。
2. 昆山账号的所有者签名文件在工程外 `~/.gsmanager-signing/owner-release.pk8`，私有目录 `0700`、普通文件 `0600`，均须归当前用户，禁止链接。不得把密钥内容放入脚本、提交命令、日志、缓存或交付物。只允许审核过的源码与依赖在有签名权限的账号下构建；无密钥、权限错误或公钥不匹配时停止，不生成替代身份。
3. `cache/roots.pem` 是公开 CA 集，`cache/cargo.tar` 为 Cargo registry 下的 `index` 和 `cache`，`cache/windows-crates.tar` 为按锁文件校验过的 Windows 增量 crate，`cache/go.tar` 为 Go 模块缓存 `cache` 下的 `download`。首次准备或换工具链时核实缓存来源与摘要；[工具锁](../hpc/tools.lock)固定工具链及国内下载地址。即使缓存齐备，作业仍须联网拉取代码。只在获批的提交命令中按 SCNet 规则为拉取和下载子进程提供 `online` Bash 函数；Git 使用 SSH，需验证计算节点到 GitHub 的 SSH 通路，不能仅凭 HTTP 代理可用判定成功。计算节点本地临时盘至少留 16 GiB。
4. 按 SCNet 规则核实 `whichpartition`，使用昆山 `kshctest` 单节点、`glibc_version: "2.33"` 和 `exclusive: true`（可能整节点计费），建议 16 核、32 GiB，时限依据实测选择。每次在 `~/scnet-hpc-jobs` 下新建独立 `0700` 目录，预检绑定脚本、工具锁、配置及种子缓存摘要。作业在定义 `online` 的同一 Bash 中调用 `. "$HOME/Code/GSManager4/hpc/build.sh"`，再次拉取并核对两仓最新提交。失败、分支变化或与审批不符时停止，重新执行第 1 步；不允许用旧缓存继续。成功后只用这两个提交执行 `git archive`，不合并、不重置工作树、不中途换版本。双平台共用这一快照，在作业日志和 `SOURCE.txt` 记录两仓来源。签名和编译阶段离线。
5. 成功验包后覆盖 `dist/latest/` 下同路径的同名文件，不清空目录；不同名的旧文件不算本批制品。根目录保留两份完整 ZIP、`LICENSE-GSM-agent.txt`、`SOURCE.txt` 和 `SHA256SUMS.txt`，签名插件单包按平台放在 `plugins/linux-x86_64/` 和 `plugins/windows-x86_64/`。发布和取回共用 `dist/.latest.lock`：取回时持共享锁，校对清单自身摘要与对应成功作业日志一致，从清单取文件，并执行 `sha256sum -c SHA256SUMS.txt`。例如，从工程根用 `flock -s dist/.latest.lock bash -c 'cd dist/latest && sha256sum -c SHA256SUMS.txt'` 验证当前批次。若切换中途失败，不能把旧清单或部分更新当作新交付。正式 GitHub Release 的附件仍然平铺。
6. Linux 文件组合含静态执行器，同一签名组合原件嵌入外包并绑定到重建的安装入口。脚本调用项目签名工具和面板 `TestBuiltDistribution` 核对两套包；取回后仍须在 Windows 核对交叉产物 `release-info`、协议描述符、签名和依赖。不得把静态校验当作安装实测。失败看对应作业日志，不以临时目录、旧批次或本机补包代替。

## 首次配置

1. GitHub 打包使用主仓 `release-signing` 的发行签名 Secret 和 `GSM_RELEASE_PUBLIC_KEY_HEX` 公钥变量。按需为该环境放行受信 `main` 分支和正式发行标签；昆山使用本机已有的所有者私钥。Docker 构建只读取发行公钥，不读取签名私钥。公开组件由 GitHub 内置令牌检出，无需配置额外组件访问令牌。
2. RainS3 凭据仅配置在昆山账号的私有共享目录。上传节点须能读取 `~/.config/proxy-url` 和 AWS 配置，并能在默认 glibc 下运行支持 `IfMatch` 和 `IfNoneMatch` 的 AWS CLI、`jq`、`curl`、`unzip` 和 `zipinfo`；工具可放到工程的私有 `cache/release-tools` 目录，或由 `PATH` 提供。手动配置时可先将私有工具目录加入 `PATH`，执行 `umask 077` 和 `aws configure --profile gsmanager-rains3`。发版和恢复会自动选用已配置的 `gsmanager-rains3`，也可显式选择其他共享 AWS 配置或 profile；不传登录会话的访问密钥或代理值到 Slurm，不把密钥写入项目或聊天。接口 `https://cn-nb1.rains3.com`、区域 `rainyun`、桶 `public-files`、前缀 `开源项目/GSManager4/latest/` 沿用原路径。发布身份只需要该前缀的读写权限，不授予删除或其他前缀权限。首次上线前在隔离前缀核对计算节点可联网、缺失对象返回 404、两种条件写拒绝冲突；不降级为无条件覆盖。GitHub Actions 无需雨云密钥。
3. 工作流按锁定的精确提交构建，不检测匿名源码可见性，也不上传源码归档。`SOURCE.txt` 和 RainS3 索引的 `agentSourceUrl` 只标明构建来源，可能需仓库权限。分发授权、第三方许可和随包声明由发行负责人按实际授权处理；签名不代替许可核验。
4. RainS3 如启用对象版本化，应按发行前缀为非当前版本配置生命周期。恢复自动发布前核对任何手动写入的 `latest/` 对象，包括索引、精确键、摘要及 `gsm-tag` 元数据；不要用无条件覆盖或批量删除解决冲突。
5. 稳定发行时的 Docker 推送使用 `release-docker` 环境，只放行受信正式标签；手动推送使用独立的 `release-docker-manual` 环境，只放行 `main`。在各自环境配置 Secrets `GSM_DOCKERHUB_USERNAME`、`GSM_DOCKERHUB_TOKEN`，令牌只授予目标仓库所需的写入权限。Docker 构建阶段只读取 `release-signing` 的发行公钥，不拿签名私钥或 Docker Hub 凭据。

## 发起一次发行

1. 按[主仓发行规则](../AGENTS.md#四编译交付实测按需)确定上一成功发行的基线。对比主仓和所锁定组件的提交：`git log <上一标签>..<候选提交>`、`git diff --submodule=log <上一标签> <候选提交>`，再分别到组件仓检查旧新指针间的 `git log` 和文件差异。记录受影响插件 ID、平台、依赖、版本、退役以及升级注意事项。首次发行核实锁定版本的实际能力；预发行不得截断下一正式版的变更范围。
2. 与负责人核对范围、锁定提交、发布标签、附件，以及将自动触发的主仓「打包 GSManager 4」工作流。Release 正文由负责人自行编写，流程不检查正文内容、标题或是否为空，也不会改写正文。
3. 将工作流及锁定指针先推到 `main`。获准后在包含该工作流的提交创建标签并推送；普通标签和附注标签均可。发布人到 GitHub Releases 选择该已存在的标签，勾选 **Set as a pre-release** 并发布，不只保存草稿。推标签本身不触发发行；正式版用 `vMAJOR.MINOR.PATCH`，RC 用 `vMAJOR.MINOR.PATCH-rc.N`。
4. GitHub Actions 按标签自行构建双平台签名套件，将同次构建的附件上传原 Release。稳定标签的附件大小、SHA-256 全部核对后才去掉 Pre-release；同次运行也会用自己构建的 Linux 套件构建和推送 Docker 镜像。RC 保持预发行，不改稳定 Docker 滚动标签。雨云独立发：在昆山登录节点运行 `./submit.sh release <标签>`，脚本在备料前创建编译和上传作业，本人确认后解除编译保留，上传只在编译成功后运行；`RELEASE-NOTES.md` 只指向对应 GitHub Release，不读取正文。两个渠道互不等待。
5. **手动默认构建并推送镜像：** 在「打包 GSManager 4」中选 `main`，保留 `publish_docker` 勾选、两个运行 ID 留空（CLI：`gh workflow run package-release.yml --ref main`）。先打包 Windows 和 Linux x86_64，再用同批 Linux 套件构建两个 Docker 镜像，验包和冒烟检查通过后推送 Docker Hub。二进制仍只上传到 Actions Artifacts，不创建 Git 标签或 GitHub Release，不写 RainS3。只需要二进制时取消勾选（CLI：`-f publish_docker=false`）。经批准补发 GitHub 附件时，只填原标签构建的运行 ID，例如 `gh workflow run package-release.yml --ref main -f release_from_run=<运行ID>`。要求原标签预检及两平台打包成功、原制品仍在、标签未变。补发不受 `publish_docker` 默认值影响，不会重编、推送 Docker 镜像或访问 RainS3，也不会覆盖不同内容的同标签附件。
6. 发布失败先分别查看原 Slurm 作业、Actions 运行和各自的线上对象。HPC 已编译成功但上传中断时，按原绝对作业目录执行 `--resume-release`；优先复用已验签的同批制品，不因补传而重编。RainS3 同标签重发也逐个条件覆盖本批对象，不比较旧文件摘要来决定是否跳过，全部公网校验通过后才更新索引。Actions 已出包但附件上传失败时，优先复用本批构建制品，仍禁止覆盖 GitHub 同标签的不同字节。不要移动标签或让旧版覆盖新版。RainS3 多个对象不能原子切换；下载摘要与索引不符时不要安装。
7. **只推送已有 Docker 镜像：** 先从 `main` 运行「构建 Docker 镜像制品」，输入与该提交相同且已成功的 Linux 打包运行 ID。构建及冒烟检查通过后，在「打包 GSManager 4」中选 `main`，只填 `docker_from_run` 为 Docker **构建**的运行 ID（URL `/actions/runs/` 后面的数字，不是 `#` 后的序号）。例如 `gh workflow run package-release.yml --ref main -f docker_from_run=<Docker构建运行ID>`。这只复用现成镜像归档，重新核对摘要、提交和线上新旧顺序后推送 `latest`、`panel-latest`；不重编、不创建 Git 标签或 GitHub Release。两个标签依次推送，失败时须先核对线上实际结果。

**检出报子模块缺少 URL：** `fnos/` 和 `official_website/` 是独立仓，不加入主仓。主仓提交里的子模块路径必须在 [`.gitmodules`](../.gitmodules) 中有对应 URL；在仓库索引修正后，需要从包含修复的提交发起发行，重跑旧运行仍会检出旧提交。

**签名与封套：** 外层 ZIP 不是签名主体；签名内包按 ZIP Store 保留原字节。Linux 外层另在 `web-upgrade/file-components-linux-x86_64.tar.gz` 中保留同批签名 `file.manager` 独立包的原件（包含执行器），不另发附件。签名后从组合原件取得 SHA-256，只重建使用该摘要及发行公钥的 Linux 安装入口，不把私钥带入重编；脚本重新核对入口和套件摘要。旧套件没有此组合仍兼容补发；不能把其他批次组合放入当前套件或在网页写入节点信任。

**许可证换行导致的旧运行上传失败：** 新组包直接读取组件提交中的许可证原字节。旧运行的两平台套件若都已生成，可以用新版[附件发布脚本](../.github/scripts/publish-github-release.ps1)直接复核原运行制品，不重跑标签绑定的旧脚本。按该运行的上传日志传入原运行编号、原 Release ID、标签及标签对象、主仓和两组件提交，先用 `-VerifyOnly` 只读检查。仅当 Agent 许可证的 CRLF 转为 LF 后逐字节相同才接受，公共附件取 Linux 原件，不改已有套件或签名包；真实内容、其它公共附件或制品摘要不合仍停止。获准上传时使用相同参数去掉 `-VerifyOnly`。这只补 GitHub 附件，Docker 须另外核对原运行状态。

## 构建和发布 Docker 镜像

- **稳定标签发行和在 `main` 手动运行并启用 `publish_docker`** 都会联动构建、推送 `xiaozhu674/gameservermanager:latest`、`:panel-latest`（`linux/amd64`）。镜像始终使用该次 Actions 自己构建的 Linux 套件，不读取雨云。
- **新镜像仓首次发布前**，先确认现有 `latest` 的用途和使用者。旧镜像缺少可核验的 OCI 来源或提交时，滚动发布会停止，不会覆盖旧标签。此时手动构建请取消 `publish_docker`。仅更改推送地址不会迁移已有镜像；两种新镜像都发布并核验后，再通过 `GSM_IMAGE` 切换 Compose 的拉取地址。
- **正式版 Docker 推送失败**且 Release 已转正、同次 Docker 构建成功、镜像归档仍在时，在「打包 GSManager 4」的 `main` 手动入口填原发行运行的 `docker_from_run`。这会核对原标签仍指向原提交，加载原归档并执行正常防回退检查，只使用手动发布环境推送两个 Docker 标签，不重新打包，也不更新 Release 或雨云。
- **手动仅验证镜像**用「构建 Docker 镜像制品」工作流，在 `main` 填入同提交、已成功的「打包 GSManager 4」运行 ID。它复用已有 Linux 制品，不触发 Windows 构建、不重新签名、不推送标签或发布 GitHub Release。用构建产出的 `docker-images` 制品核对归档和两镜像 ID。
- **本机仅构建**：在 Linux 配置项目原有发行公钥 `GSM_RELEASE_PUBLIC_KEY_HEX`，运行 `bash docker/build.sh <gsmanager-linux-x86_64.zip>`；不需要私钥。可用 `GSM_STEAM_BASE` 指定实际同源 Steam 基础镜像的完整引用；省略仓库时交给 Docker 自己解析。`bash docker/smoke.sh` 用无网络、无端口映射的独立容器检查两个镜像正式入口的启动、健康和停机。
- 正式推送前核对远程标签未变和线上镜像提交来源，防止旧运行覆盖新镜像。OCI 仓库不能原子地更新两个标签；若部分成功，先按同批元数据核对现有标签，再按批准的原运行修复，不用不同镜像代替同批制品。用户启动、镜像更新与文件卷说明见 [Docker 部署](../GSM-Docs/docs-deploy/install/docker.mdx)。
