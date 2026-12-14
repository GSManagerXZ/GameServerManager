# GSManager 4.0

**用浏览器部署和管理你自己的游戏服务器。**

无论你是和朋友一起开服，还是要维护多台机器，都可以在一个面板里启动和停止游戏服务端、查看控制台和日志、管理存档与配置。你可以部署受支持的 Minecraft Java 或 Steam 游戏服务端，也可以将已有的游戏服务端添加为实例。

[下载安装](#下载安装) · [开始使用](#开始使用) · [反馈问题](https://github.com/GSManagerXZ/GSManager4/issues)

---

## 我需要安装什么？

GSManager 由两部分组成：**Panel** 是你在浏览器里打开的管理界面；**Agent** 装在运行游戏的机器上，负责启动游戏、读取日志和处理文件。装了 Agent 的机器，在面板里就叫一个**节点**。

| 你的情况 | 怎么装 |
| --- | --- |
| 只有一台机器，想先开一个服 | 在同一台机器上同时安装 **Panel 和 Agent**。 |
| 游戏服分布在多台机器上 | 选一台机器装 **Panel**，每台游戏服务器装 **Agent**，再把它们添加到同一个面板。 |

## 下载安装

安装文件发布后，请从 [GitHub Releases](https://github.com/GSManagerXZ/GSManager4/releases) 对应版本的 **Assets** 下载。首次安装需要以下两件文件，不是页面里的 `Source code` 源码包。

| 平台 | 完整离线包 | 安装入口 |
| --- | --- | --- |
| Windows x86_64 | `gsmanager-windows-x86_64.zip` | 双击 `gsm-setup.exe` |
| Linux x86_64 | `gsmanager-linux-x86_64.tar.gz` | 在终端执行 `bash gsm-setup.sh`（受管安装需要 systemd） |

把**同一次发布、同一平台**的完整离线包和安装入口放进同一个文件夹，**不用解压离线包**。运行安装入口，按提示选择要安装的组件。安装 GSManager 本身不需要 Git、编译工具或在线下载安装依赖；部署游戏或准备运行环境时，仍可能需要联网。

## 开始使用

1. **登录面板。** 安装 Panel 时按提示创建管理员账号。安装后用浏览器打开安装时配置的地址，用该账号登录。
2. **确认节点。** 同机一起安装 Panel 和 Agent 时，安装器会尝试登记「本机节点」。如果没有登记成功，或 Agent 装在另一台机器上，用 Agent 安装入口「高级设置」里的接入信息，在面板的「节点」页添加。不要公开节点连接令牌。
3. **添加游戏服务器。** 在「游戏部署」选择受支持的游戏，或在实例管理中添加已有服务端。按页面提示准备所需的插件和运行环境，例如 Minecraft Java 所需的 Java 环境、Linux Steam 部署所需的 Docker。
4. **启动并查看控制台。** 打开实例详情，点击启动。确认控制台显示游戏已启动后，玩家用**游戏服务器的地址和游戏端口**连接，而不是面板地址。

更新时也可以使用同平台新包和配套安装入口，只选择需要更新的组件。建议先备份面板数据和游戏存档。面板对外提供访问时，建议使用 HTTPS。

## 项目链接

- **官网、文档站：** 后续补充。
- **问题反馈：** [GitHub Issues](https://github.com/GSManagerXZ/GSManager4/issues)。请注明版本、操作系统、复现步骤和脱敏后的错误信息。

## 源码与开发

| 仓库 | 内容 |
| --- | --- |
| **GSManager4**（当前仓库） | 项目入口、跨组件构建与发布，锁定配套的组件版本。 |
| [GSM-panel](https://github.com/GSManagerXZ/GSM-panel) | Web 管理面板，负责用户、权限、节点和实例管理。 |
| [GSM-agent](https://github.com/GSManagerXZ/GSM-agent) | 节点程序、插件 SDK、业务插件和统一安装工具。 |

联调或打包请用 `git clone --recurse-submodules https://github.com/GSManagerXZ/GSManager4.git` 检出主仓及两个组件。有现成工作副本时，在主仓运行 `git submodule update --init --recursive`。维护配套版本时，先提交并推送组件，再更新主仓的子模块指针。

[项目规则](AGENTS.md) · [面板与联动开发](GSM-panel/docs/development.md) · [Agent 独立开发](GSM-agent/docs/development.md) · [构建与发布](docs/release.md)
