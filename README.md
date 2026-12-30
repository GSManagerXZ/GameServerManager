<h1 align="center">GSManager 4.0</h1>
<p align="center"><strong>在一个浏览器窗口里，管理一台或多台游戏服务器。</strong></p>
<p align="center">
  <a href="https://www.gsmanager.cn/">官网</a> ·
  <a href="https://github.com/GSManagerXZ/GameServerManager/releases">下载与更新</a> ·
  <a href="#快速开始">快速开始</a> ·
  <a href="https://github.com/GSManagerXZ/GameServerManager/issues">反馈问题</a> ·
  <a href="https://qm.qq.com/q/oNd4HvMj6M">加入 QQ 群</a>
</p>
<p align="center">
  <img alt="Windows x86_64" src="https://img.shields.io/badge/Windows-x86__64-1769aa">
  <img alt="Linux x86_64" src="https://img.shields.io/badge/Linux-x86__64-b76116">
  <a href="docker/compose.yaml"><img alt="Docker Compose" src="https://img.shields.io/badge/Docker-Compose-086dd7?logo=docker&amp;logoColor=white"></a>
</p>
<img width="2000" height="1045" alt="01-dashboard-overview" src="https://github.com/user-attachments/assets/01deb52a-a088-49c6-b06c-d7443ae0d23a" />

用 GSManager 部署 Minecraft Java 或受支持的 Steam 游戏服务端，也可以接管已有实例。开服后，在同一个面板里控制启停、查看实时日志、编辑配置和管理存档。

## 快速开始

### 1. 选择安装位置

GSManager 由两部分组成：**Panel** 是你在浏览器里打开的管理界面；**Agent** 装在运行游戏的机器上，负责启动游戏、读取日志和处理文件。装了 Agent 的机器，在面板里就叫一个**节点**。

| 你的情况 | 怎么装 |
| --- | --- |
| 只有一台机器，想先开一个服 | 在同一台机器上同时安装 **Panel 和 Agent**。 |
| 游戏服分布在多台机器上 | 选一台机器装 **Panel**，每台游戏服务器装 **Agent**，再把它们添加到同一个面板。 |
| 已有面板，要增加一台机器 | 新机器只装 **Agent**，再从原面板添加节点。 |

### 2. 下载并安装

打开 **[GitHub Releases](https://github.com/GSManagerXZ/GameServerManager/releases)**，在对应版本的 **Assets** 中选择完整套件，按发行说明核对 SHA-256。若尚无 4.0 附件，请等待发布，`Source code` 不是安装包。

| 平台 | 完整套件 | 解压后运行 |
| --- | --- | --- |
| Windows x86_64 | `gsmanager-windows-x86_64.zip` | 双击 `gsm-setup.exe` |
| Linux x86_64 | `gsmanager-linux-x86_64.zip` | 执行 `bash gsm-setup.sh`（受管安装需要 systemd） |

> [!TIP]
> 只解压外层 ZIP。把安装程序和内层签名包留在同一目录，按菜单选择组件。安装 GSManager 不需要 Git 或编译工具，下载游戏和准备运行环境时可能需要联网。

### 3. 启动第一个游戏实例

1. **登录面板。** 安装 Panel 时按提示创建管理员账号。安装后用浏览器打开安装时配置的地址，用该账号登录。
2. **确认节点。** 同机一起安装 Panel 和 Agent 时，安装器会尝试登记「本机节点」。如果没有登记成功，或 Agent 装在另一台机器上，用 Agent 安装入口「高级设置」里的接入信息，在面板的「节点」页添加。不要公开节点连接令牌。
3. **添加游戏服务器。** 在「游戏部署」选择受支持的游戏，或在实例管理中添加已有服务端。按页面提示准备所需的插件和运行环境，例如 Minecraft Java 所需的 Java 环境、Linux Steam 部署所需的 Docker。
4. **启动并查看控制台。** 打开实例详情，点击启动。确认控制台显示游戏已启动后，玩家用**游戏服务器的地址和游戏端口**连接，而不是面板地址。

## 更新与支持

升级前请备份面板数据和游戏存档，保留上一版套件。用新版套件的安装入口选择「从离线包安装 / 更新组件」。兼容性和回退步骤见[构建与发布](docs/release.md#下载升级及回退)。

遇到问题时，请在 [Issues](https://github.com/GSManagerXZ/GameServerManager/issues) 提供版本、操作系统、复现步骤和脱敏后的日志。不要附上密码、令牌或私钥。

> [!WARNING]
> [3.0 源码已归档](https://github.com/GSManagerXZ/GameServerManager3)。旧版存在已知安全问题，请勿将 3.0 面板暴露在公网。

<details>
<summary><strong>参与开发和构建</strong></summary>

本仓保存构建与发布流程、跨组件规则及子模块指针。仅安装或使用 GSManager 无需克隆仓库。

| 公开仓库 | 从这里开始 |
| :--- | :--- |
| [GSM-panel](https://github.com/GSManagerXZ/GSM-panel) | Web 管理面板、用户权限与实例管理 |
| [GSM-agent](https://github.com/GSManagerXZ/GSM-agent) | 节点程序、插件 SDK 与安装工具 |
| [GSM-Docs](https://github.com/GSManagerXZ/GSM-Docs) | 部署、使用和插件开发文档 |
| [Game_container](https://github.com/GSManagerXZ/Game_container) | 游戏运行环境镜像 |

一次克隆主仓和全部配套组件，无需个人访问令牌：

```bash
git clone --recurse-submodules https://github.com/GSManagerXZ/GameServerManager.git
```

已有工作副本可用 `git submodule update --init --recursive` 同步组件。提交变更时，先推送组件仓，再更新主仓指针。

[项目规则](AGENTS.md) · [路线图](docs/roadmap.md) · [构建与发布](docs/release.md)

</details>
