# GSManager 4.0 项目路线图

这是项目级路线参考，不是实施清单。正式面板先做框架和统一部署，再逐轮接入既有 Agent 能力与 MCSManager 对照范围；当前任务以[面板开发文档](../GSM-panel/docs/development.md)为准。负责人单独发起 Agent 工作时用 [Agent 开发文档](../GSM-agent/docs/development.md)。下表的历史与参考验收范围不自动变成执行任务；未完成的验收继续保留。

## 组件如何配合

```text
临时客户端（以后换成 GSM-panel）
  ├─ 安全连接 → 节点 A：GSM-agent → Rutis 宿主 → 已安装的业务插件
  └─ 安全连接 → 节点 B：GSM-agent → Rutis 宿主 → 已安装的业务插件
                                              ├─ R3a：原生 PTY 插件 → 独立 Runner → 系统 PTY
                                              ├─ R3b：原生进程插件 → 独立 Runner → 普通进程或原生 PTY
                                              ├─ R3b：Linux Docker 插件 → Docker Engine → 容器及主进程 TTY
                                              └─ R4b：file.manager → 节点宿主目录
                                                  └─ R4c：供依赖文件能力的插件经内部桥接复用
```

- 对标 MCSManager 的**面板主动连接节点**，沿用 GSM 的 `gsm.agent.v1` 原生 gRPC + Protobuf（默认 HTTP/2 + TLS，保留显式 h2c）。一台节点失联不影响其他节点或已启动的游戏。Agent 主动出站是另一个可选接入模式，不更换业务协议。
- [节点通信约束](../GSM-agent/docs/constraints/node-protocol.md)区分管理与文件内容。交互终端用 gRPC 双向流，日志用服务端流；文件管理及传输任务走 gRPC，文件字节由浏览器经节点所选 HTTP(S) 直连，浏览器不持有节点管理令牌。面板网页独立支持 HTTP 和 HTTPS，不混淆面板网页与节点管理的协议配置。
- 节点内核负责安全连接、版本化请求和插件宿主。Rutis 管插件的服务注册、就绪、撤销和清理；业务动作由独立插件实现。客户端经同一公开协议调用，不直接连接 Worker 或操作节点磁盘。
- 用户授权和策略属于面板。Agent 验证对端、按插件契约执行，并处理可证明的代码风险（如文件操作偏离用户明确指定的目标）。不设通用路径、命令、盘符或 IP 白名单。Linux 文件插件由本机管理员指定一个宿主目录作为授权边界；Windows 仅使用节点运行身份的 OS 权限。边界和验收要求见[项目规则](../AGENTS.md)。
- 临时客户端和统一安装器已在 Agent 仓实现，均为节点外工具，不是空宿主的启动依赖。Panel 首轮计划复用安装器、独立更新执行器和开发入口，使两端可独立构建、安装和更新；不再建一套面板安装器。

## MCSManager 对照：参考行为，不复制实现

参考本地 `C:\Users\17737\Code\Opensource\GameServerManager3\MCSManager`，提交 [`da1cb82`](https://github.com/MCSManager/MCSManager/tree/da1cb82382750bbceed0783e54269cdf994042a6)。以下链接固定到审阅版本，GSM 不要求 Socket.IO 或 MCSM 协议兼容。

| 看哪一处 | 从中借鉴什么 | GSM 的选择 |
| --- | --- | --- |
| [Panel 连接远端节点](https://github.com/MCSManager/MCSManager/blob/da1cb82382750bbceed0783e54269cdf994042a6/panel/src/app/entity/remote_service.ts#L29) / [Daemon 认证](https://github.com/MCSManager/MCSManager/blob/da1cb82382750bbceed0783e54269cdf994042a6/daemon/src/routers/auth_router.ts#L23) | 节点按地址接入、连接后认证 | 验证安全连接，不照搬其可选 IP 白名单 |
| [实例启动分派](https://github.com/MCSManager/MCSManager/blob/da1cb82382750bbceed0783e54269cdf994042a6/daemon/src/entity/commands/dispatcher.ts#L60) | 同一实例操作可选普通进程、PTY、Docker | 用插件接不同后端；游戏所有者不是插件进程 |
| [终端桥接](https://github.com/MCSManager/MCSManager/blob/da1cb82382750bbceed0783e54269cdf994042a6/panel/src/app/service/terminal_bridge.ts#L126) | 节点控制与终端数据流可分开 | 客户端断开是取消订阅，不是结束游戏 |
| [Daemon 文件路由](https://github.com/MCSManager/MCSManager/blob/da1cb82382750bbceed0783e54269cdf994042a6/daemon/src/routers/file_router.ts#L43) | 列目录、读写等在节点落地 | 独立文件插件，按请求路径操作，不复制实例根目录限制 |
| [Docker 环境路由](https://github.com/MCSManager/MCSManager/blob/da1cb82382750bbceed0783e54269cdf994042a6/daemon/src/routers/environment_router.ts#L11) | 容器和镜像由节点管理 | Docker 是可选插件，不是安装或启动 Agent 的前提 |

## 开发顺序与出口

| 轮次 | 用户能做什么 | 历史验收与参考范围 |
| --- | --- | --- |
| R0 仓库与规则 | 从主仓检出固定版本的两个独立组件；按文档接手 | 三仓远端存在；Windows、Linux 干净检出并核对 gitlink |
| R1 框架与临时客户端 | 在标准模式填参数调用示例插件；在高级模式重现同一个真实请求 | 真 Rust + Rutis 宿主；零插件可启动；单个插件安装、热更新、同版重载、卸载、坏包回退；不重启 Agent，不影响无依赖的第二插件。见[R1 验收记录](../GSM-agent/docs/verification/r1.md) |
| R2 统一安装/管理 | 在离线压缩包旁启动唯一入口，按清单选择安装或更新 Agent、插件；重跑同一入口进入管理 | Windows、Linux 均从同目录发行包完成离线首装、选择性更新；无包时仍能管理已安装的服务和插件。见[安装管理约束](../GSM-agent/docs/constraints/installer.md) |
| R3a 原生 PTY（候选包已验收） | 在调试客户端使用原生终端，离开再接回原程序 | Windows/Linux 原生终端跨插件换代、Agent 退出后接回同一次运行，输入、输出和缩放实测通过；操作见[节点与面板维护](../GSM-Docs/docs-deploy/usage/node-maintenance.mdx)。 |
| R3b 进程管理（候选包主流程已验收） | 默认以普通进程启动，按实例选择原生 PTY，或在 Linux 以 Docker 镜像启动并打开容器终端 | 三种启动方式的控制与重新接回见[创建与管理实例](../GSM-Docs/docs-deploy/usage/manage-instances.mdx)；历史验收证据保留在 Git 记录。 |
| R4a 出站联网（候选包已验收） | 选装 Go 联网 Worker；业务插件通过 SDK 发 HTTP、WebSocket 和文件传输，按次可设限速 | 两端出站、限速、进度、插件切换和离线选装见[流与插件间调用](../GSM-Docs/docs-agent/streams-and-bridge.mdx)；历史验收证据保留在 Git 记录。 |
| R4b 文件管理（候选包已验收） | 增删改查宿主文件和目录，压缩/解压常用格式；浏览器经 HTTPS 直传，下载可按次限速；节点可通过出站联网插件离线下载并取消任务 | 权限、链路和真实操作说明见[实例文件管理](../GSM-Docs/docs-deploy/usage/instance-files.mdx)；历史验收证据保留在 Git 记录。 |
| R4c 文件管理基础能力（已实现，双平台正式候选主流程通过） | 需要操作节点宿主文件的插件，统一依赖可独立选装的 `file.manager`，不再各自实现文件管理 | Windows、Linux 的独立 Worker 读写、取消与重载契约见[流与插件间调用](../GSM-Docs/docs-agent/streams-and-bridge.mdx)；历史验收证据保留在 Git 记录。 |

原生 Runner 和 Docker Engine 各自持有实例。Docker 插件的主进程 TTY 复用同一个客户端终端入口和 `TerminalService/Attach`。0.3.0 异步任务的历史发行验收缺口仍见[异步任务验收记录](../GSM-agent/docs/verification/async-tasks.md)。

## 后续不能破坏的进程约定

- 原生 Runner 独立于 Agent 和 Worker 持有受管进程与可选 PTY。Windows 使用 Job 和可选 ConPTY，Linux 使用独立 systemd 激活和系统 PTY。接回时核对所有者与运行代次。
- Docker Engine 持有容器及 TTY。重新 attach 依据实例标识、运行代次与实际容器 ID。标准输入与 TTY 在创建容器时配置。
- 连续性验收用受管实例自身持续输出或业务探针，核对 Agent 退出期间仍在运行。恢复后查询原运行代次，有终端时继续在原终端输入并验证输出和实际尺寸。
