# GSManager 4.0

GSManager 以节点为单位管理游戏服务器。一个 `GSM-panel` 可以连接多个 `GSM-agent`；面板决定谁能做什么，节点执行收到的请求。当前只规划和开发 Agent，正式面板没有开发排期。

Agent 组件已有可运行的框架、插件、调试客户端和离线安装入口。普通原生进程、按实例选用的 PTY 及 Linux Docker 已完成 R3b 候选包主流程验收，现进入 R4 文件管理首版设计。实际可用能力和验收边界见[统一使用文档](GSM-agent/docs/usage.md)。

## 给开发模型的唯一文档

**[GSM-agent 开发文档](GSM-agent/docs/development.md)** 是唯一任务入口。每轮的范围、步骤、应交付的产物和验收条件都在同一份文件中；所需约束由它链接。换轮原地替换上一轮的任务正文，不留旧任务副本。代码完成后交付实际编译的安装包或对应文件，默认不做运行实测；本轮明确要求或开发者提前说明需要实测时，才在隔离环境按范围执行。产物、使用方式和验证状态记在[统一使用文档](GSM-agent/docs/usage.md#verification)，不另写阶段教程或总结。

主仓保留[项目规则](AGENTS.md)、[整体路线图](docs/roadmap.md)和 [R0 仓库验收记录](docs/r0-verification.md)，供查阅，不用于单独派发开发任务。

## 仓库

| 仓库 | 所有权 |
| --- | --- |
| [GSManager4](https://github.com/GSManagerXZ/GSManager4) | 跨组件规则、路线图、仓库验收记录和两个组件的精确版本；不另存 Agent 开发任务 |
| [GSM-agent](https://github.com/GSManagerXZ/GSM-agent) | Agent 开发文档与约束、Rust 节点、插件 SDK 与插件，以及开发期客户端和统一安装工具 |
| [GSM-panel](https://github.com/GSManagerXZ/GSM-panel) | 正式面板占位；本期不建面板工程，不把调试客户端放在这里 |

两个组件是 Git 子模块，不是复制进主仓的源码目录。开发者需要能读取三个仓库。新检出：

```sh
git clone --recurse-submodules https://github.com/GSManagerXZ/GSManager4.git
```

已有检出，在主仓执行 `git submodule update --init --recursive`。`git submodule status` 显示主仓锁定的组件版本；子模块处于 detached HEAD 是正常的。要改组件，先进入对应目录切到开发分支，先提交、推送组件，再在主仓提交对应子模块指针。以上是**开发者**流程；最终用户不需要 Git 或 Rust。
