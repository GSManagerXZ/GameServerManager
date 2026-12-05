# GSManager 4.0 项目路线图

本轮定架构、立规则、发布仓库。下列 R1 起都是待开发工作；只有上一轮有真实验收结果，才进入下一轮。**不为正式面板制定功能计划。**

## 组件如何配合

```text
临时客户端（以后换成 GSM-panel）
  ├─ 安全连接 → 节点 A：GSM-agent → Rutis 宿主 → 已安装的业务插件
  └─ 安全连接 → 节点 B：GSM-agent → Rutis 宿主 → 已安装的业务插件
                                              ├─ 以后：原生实例插件 → 独立 Runner → 游戏 / PTY
                                              └─ 以后：容器插件     → Docker Engine → 游戏容器
```

- 对标 MCSManager 的**面板主动连接节点**。每个节点有自己的地址、身份和能力表；一个节点失联不影响其他节点或已启动的游戏。R1 先用临时客户端接一台真实节点，不引入云中转、节点发现或集群调度。
- 节点内核负责安全连接、版本化请求和插件宿主。Rutis 管插件的服务注册、就绪、撤销和清理；业务动作由独立插件实现。客户端经同一公开协议调用，不直接连接 Worker 或操作节点磁盘。
- 用户授权和策略属于面板。Agent 只验证对端连接、按插件契约执行、返回结果。OS 允许的命令、路径和盘符不得因项目自行加设规则而被拦截；OS 拒绝则保留原因。
- 临时客户端和统一安装器都是节点外工具，不是空宿主必须先安装的“业务插件”。实现先放在 Agent 仓的 `tools/dev-client`、`tools/setup`（拟定位置）。安装器与节点进程分开，组件检测/选择能容纳未来的 Panel；不为此开第三个业务仓库。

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

| 轮次 | 用户能做什么 | 进入下一轮前要看到什么 |
| --- | --- | --- |
| R0 仓库与规则（本次） | 从主仓检出固定版本的两个独立组件；按文档接手 | 三仓远端存在；Windows、Linux 干净检出并核对 gitlink |
| R1 框架与临时客户端 | 在标准模式填参数调用示例插件；在高级模式重现同一个真实请求 | 真 Rust + Rutis 宿主；零插件可启动；单个插件安装、热更新、同版重载、卸载、坏包回退；不重启 Agent，不影响无依赖的第二插件。见 [R1 任务书](round-01-agent.md) |
| R2 统一安装/管理 | Windows 双击或 Linux 执行一个脚本，安装后重跑同一入口管理 | 从实际发行包走完首装、单插件维护、服务启停/重载、完全卸载；无须开发环境。见 [R2 任务书](installer.md) |
| R3 宿主原生实例与终端（优先） | 启停真实游戏进程、收日志、输入、按实例启用 PTY | 普通/PTY 分别验；Windows、Linux 重启 Agent 及换代插件后仍能接回原运行代次 |
| R4 文件管理 | 在标准模式浏览、创建目录、读写文件；高级模式可复现 | 证明安装根外和 Windows 其他可写路径正常工作；OS 拒绝能得到真实错误。之后再逐项立项传输等功能 |
| R5 Docker 实例与终端 | 在支持 Docker 的节点创建、启停、接回容器，操作容器主进程终端 | 同一容器 ID 跨 Agent 重启保留；以实际输入/输出/resize 区分主进程 attach 与独立 exec Shell |

R3–R5 是排队顺序，不是本轮交付。命令执行与长期托管游戏进程也要分开：前者关心输出与退出码；后者关心运行代次、进程树、终端所有权和恢复。具体命令插件随对应功能另立任务。

## 后续不能破坏的进程约定

- 原生宿主：由独立的节点 Runner 持有进程树、输入输出与可选 PTY，独立于 Agent 和 Worker 启停。Windows 研究 Job Object / ConPTY，Linux 研究进程组 / PTY。不要仅保存 PID 后声称可重连接管。
- 容器：Docker Engine 持有容器；用实例标识、运行代次与实际容器 ID 核对后重新 attach。启用 TTY/保留标准输入是实例配置，不是每次连接临时新开 Shell。
- 验收必须做三件事：启动真实实例并持续产生可观察输出；换代插件和重启 Agent；确认原连接或业务探针、原运行代次、后续输入输出均正常。界面重新显示“运行中”不算。Runner 自身升级、宿主 OS 重启是另一个问题，不作同等承诺。
