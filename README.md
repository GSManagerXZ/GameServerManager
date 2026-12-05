# GSManager 4.0

GSManager 以节点为单位管理游戏服务器。一个 `GSM-panel` 可以连接多个 `GSM-agent`；面板决定谁能做什么，节点执行收到的请求。当前只规划和开发 Agent，正式面板没有开发排期。

**当前交付：仓库初始化、项目规则和开发任务书。** 这不是软件发行版，尚无可运行的 Agent、调试客户端、Windows 安装包或 Linux 安装脚本。

## 从哪里开始

| 要做的事 | 入口 |
| --- | --- |
| 核对本次发布、双平台递归检出和清理结果 | [R0 仓库验收记录](docs/r0-verification.md) |
| 接手开发，明确哪些事不能擅自做 | [项目规则](AGENTS.md) |
| 了解 MCSManager 对照点、组件职责和开发顺序 | [项目路线图](docs/roadmap.md) |
| 开始第一轮：Rust + Rutis 插件宿主 | [R1 开发任务与验收](docs/round-01-agent.md) |
| 与宿主并行开发可供真人使用的测试工具 | [临时客户端：高级模式与标准模式](docs/dev-client.md) |
| 框架交付后制作唯一安装和管理入口 | [R2 交互式安装器任务书](docs/installer.md) |
| 为后续一个具体功能立项 | [功能任务模板](docs/task-template.md) |

## 仓库

| 仓库 | 所有权 |
| --- | --- |
| [GSManager4](https://github.com/GSManagerXZ/GSManager4) | 规则、功能设计、验收记录和两个组件的精确版本 |
| [GSM-agent](https://github.com/GSManagerXZ/GSM-agent) | Rust 节点、插件 SDK 与插件；开发期间也存放临时客户端和统一安装工具的实现 |
| [GSM-panel](https://github.com/GSManagerXZ/GSM-panel) | 正式面板占位；本期不建面板工程，不把调试客户端放在这里 |

两个组件是 Git 子模块，不是复制进主仓的源码目录。开发者需要能读取三个仓库。新检出：

```sh
git clone --recurse-submodules https://github.com/GSManagerXZ/GSManager4.git
```

已有检出，在主仓执行 `git submodule update --init --recursive`。`git submodule status` 显示主仓锁定的组件版本；子模块处于 detached HEAD 是正常的。要改组件，先进入对应目录切到开发分支，先提交、推送组件，再在主仓提交对应子模块指针。以上是**开发者**流程；最终用户不需要 Git 或 Rust。
