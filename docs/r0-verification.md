# R0 验收：三仓初始化与递归检出

日期：2026-12-05。本次验收对象是仓库和规划文档，不是 Agent、插件或安装器运行时。

## 已发布的基线

| 仓库 | 接受验证的提交 | 主仓关系 |
| --- | --- | --- |
| [GSManager4](https://github.com/GSManagerXZ/GSManager4) | `9ae4fee31c44854c0d15bfa516892a9c5af1b210` | 新主线首个提交；本验收记录在其后补交 |
| [GSM-agent](https://github.com/GSManagerXZ/GSM-agent) | `ff3062e025187878b8f6ec48e504b566ee9bce3b` | Git 子模块，模式 `160000` |
| [GSM-panel](https://github.com/GSManagerXZ/GSM-panel) | `6357ccd83581a4668e10adfa79cf94665fe2072e` | Git 子模块，模式 `160000`，仅面板占位 |

三个仓库均为私有。两个组件先正常推送，主仓再用锁定原 SHA 的 `--force-with-lease` 覆盖 `main`。覆盖前的主仓提交 `2c7710a7cf821f323a2db4199d03f5acbdce8d9c` 已在初始化工作站保留为本地分支 `archive/pre-gsm4-reinit-20261205`；未强推其他分支或组件仓。

## 双平台实际结果

| 检查 | Windows 本机 | Linux 测试机 `192.168.10.66` |
| --- | --- | --- |
| 来源与隔离 | Git 2.54.0.windows.1，HTTPS，从 GitHub 克隆到独立临时目录 | Git 2.43.0、x86_64，DSH Remote-SSH 连接，使用测试机已有的 GitHub SSH 身份，在 `/root/Code/GSManager4` 下创建临时子目录 |
| 全新 `clone --recurse-submodules` | 成功，父仓与两子仓 HEAD 命中上表 | 成功，父仓与两子仓 HEAD 命中上表 |
| 指针与完整性 | 主仓记录的两个 SHA 与各子仓 HEAD 一致；三个仓库 `fsck --strict --no-dangling` 通过 | 同左，全部通过 |
| 可交接性 | 主仓、两子仓工作树无变更；规则、路线图、首轮、客户端、安装器及任务模板可读 | 同左，全部通过 |
| 清理 | 本次测试克隆已删除 | 本次测试克隆已删除，保留原工作目录 |

复现时使用有权访问三仓的身份，从 [README](../README.md) 中的命令全新克隆；在主仓执行 `git submodule status --recursive`。可用 `git rev-parse HEAD:GSM-agent` 与 `git -C GSM-agent rev-parse HEAD` 直接对照，面板同理。

**未执行：** 没有构建、安装或启动任何 GSM 服务，没有运行游戏，也没有测试插件热更、客户端 UI 或安装流程。这些分别是 R1、R2 及后续功能的真机验收项，不能用本次 Git 检查替代。
