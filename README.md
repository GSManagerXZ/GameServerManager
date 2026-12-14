# GSManager 4.0

GSManager 以节点为单位管理游戏服务器。一个 `GSM-panel` 可以连接多个 `GSM-agent`；面板决定谁能做什么，节点执行收到的请求。实际能力、安装方式与验收状态见 [Agent 使用文档](GSM-agent/docs/usage.md)和 [Panel 使用文档](GSM-panel/docs/usage.md)。

## 下载与发布

从 [GitHub Releases](https://github.com/GSManagerXZ/GSManager4/releases) 下载正式离线安装包和独立插件包。手动构建从 [GitHub Actions](https://github.com/GSManagerXZ/GSManager4/actions/workflows/package-release.yml) 的运行记录下载。首次配置签名、发布及安装方法见 [GitHub 构建与发布](docs/release.md)。

## 开发入口

当前面板与双端联动开发只从 **[GSM-panel 开发文档](GSM-panel/docs/development.md)** 接手。负责人单独发起 Agent 任务时使用 [GSM-agent 开发文档](GSM-agent/docs/development.md)。按本轮文档编译和交付真实产物，不默认做运行实测。结项只维护当轮的一份使用文档，不另写阶段教程或总结。

主仓保留[项目规则](AGENTS.md)、[整体路线图](docs/roadmap.md)和 [R0 仓库验收记录](docs/r0-verification.md)，供查阅，不用于单独派发开发任务。

## 仓库

| 仓库 | 所有权 |
| --- | --- |
| [GSManager4](https://github.com/GSManagerXZ/GSManager4) | 跨组件规则、路线图、仓库验收记录、开发总入口和两个组件的精确版本 |
| [GSM-agent](https://github.com/GSManagerXZ/GSM-agent) | Agent 开发文档与约束、Rust 节点、插件 SDK 与插件，以及开发期客户端和统一安装工具 |
| [GSM-panel](https://github.com/GSManagerXZ/GSM-panel) | 正式面板前后端、扩展协议、面板及联动开发计划、面板交付使用说明 |

两个组件是 Git 子模块，不是复制进主仓的源码目录。开发者需要能读取三个仓库。新检出：

```sh
git clone --recurse-submodules https://github.com/GSManagerXZ/GSManager4.git
```

已有检出，在主仓执行 `git submodule update --init --recursive`。`git submodule status` 显示主仓锁定的组件版本；子模块处于 detached HEAD 是正常的。要改组件，先进入对应目录切到开发分支，先提交、推送组件，再在主仓提交对应子模块指针。以上是**开发者**流程；最终用户不需要 Git 或 Rust。
