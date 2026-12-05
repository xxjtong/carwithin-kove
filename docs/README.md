# 项目文档索引

本仓库是 [CarWithin](https://github.com/xmz28/CarWithin) 的凯越 800X 定制分支，包含 **iOS**（CarPlay → EY）与 **Android**（CarLife → EY）两条实现。

> 文档状态：**当前** = 与最新代码一致；**历史** = 按日期归档的调研/验收记录，结论以当前文档为准。

---

## 快速开始

| 文档 | 内容 |
|---|---|
| [KOVE-800X.md](KOVE-800X.md) | 使用手册：iOS / Android 安装、菜单、投屏步骤、限制 |
| [TOOLING.md](TOOLING.md) | 构建、CI、配件认证注入、侧载签名/安装、上游合并、排错 |
| [../CHANGELOG.md](../CHANGELOG.md) | iOS / Android 统一版本与优化记录 |
| [releases/](releases/) | 逐版本变更说明（改动范围、行为对比、验证、回滚） |

## 发布说明

| 版本 | 内容 |
|---|---|
| [1.0.9 系列总结](releases/1.0.9-series.md) | **1.0.9.1–1.0.9.15 总览**：基线升级 + 天气链路 11 次迭代的来龙去脉、设计取舍与实车事实（2026-12-03） |
| [1.0.9.1](releases/1.0.9.1.md) | **基线升级到上游 v1.0.9**：合并 44 个上游提交，保留 EY 定制；`.kove` 值改 100，升级后需重选输出（2026-12-03） |
| [1.0.7.4](releases/1.0.7.4.md) | 天气改为只推当前位置实时天气 + 海拔，不再下发 7 天 `forecastList`（2026-12-03） |

## 定制实现

| 文档 | 内容 |
|---|---|
| [CUSTOMIZATIONS.md](CUSTOMIZATIONS.md) | 相对上游的全部定制：功能总览、代码改动、设置键、边界 |
| [kove/android-port.md](kove/android-port.md) | Android 移植细节：CarLife 来源、EY 输出、画布/显示区域、构建与验证；**§9 与 iOS 1.0.9.15 的差距** |
| [kove/protocol.md](kove/protocol.md) | EY 协议：帧格式、11111/11113、OK 参数、天气/激活 JSON、时序 |
| [kove/protocol.docx](kove/protocol.docx) | 协议 Word 版（由 Markdown 整理，便于分享） |

## 逆向资料与证据

| 文档 | 内容 |
|---|---|
| [kove/reference/index.md](kove/reference/index.md) | 逆向资料总索引（已脱敏） |
| [凯越仪表实验测试.md](凯越仪表实验测试.md) | 凯越 625X 实车验收记录（上游） |
| [shouqu-source-evidence.json](shouqu-source-evidence.json) | 首驱仪表适配证据摘要（上游） |

## 上游功能资料（随上游同步）

- BMS：[ant-bms-display.md](ant-bms-display.md)、[ant-bms-records.md](ant-bms-records.md)、[multibrand-bms.md](multibrand-bms.md)、[ninebot-bms-display.md](ninebot-bms-display.md)、[zeeho-bms-display.md](zeeho-bms-display.md)、[yanyang-bms-experimental.md](yanyang-bms-experimental.md)
- 仪表/车型：[ns125la-adaptation.md](ns125la-adaptation.md)、[zeeho-ae4i-proplus.md](zeeho-ae4i-proplus.md)、[zeeho-seplus-experimental.md](zeeho-seplus-experimental.md)

## 历史记录（按日期归档，不再更新）

- [车型适配整合.md](车型适配整合.md)（2026-11-25 外部车型/BMS 整合）
- [摩托车协议适配调研-20261126.md](摩托车协议适配调研-20261126.md)
- [首驱仪表适配-20261127.md](首驱仪表适配-20261127.md)
- [contribution-integration-20261127.md](contribution-integration-20261127.md)

> 这些文档中的版本号、发布状态只代表当时；当前版本请看 [../CHANGELOG.md](../CHANGELOG.md)。

---

## 维护约定

1. **版本号**：iOS 跟随上游主版本（当前 `1.0.9.1`，即上游 1.0.9 + 本分支补丁号）；`CFBundleVersion` 同步 +1；Android `1.0.7-koveN`（`versionCode` +1）。
2. 每次改代码：更新对应文档（使用/实现/协议），并在 [../CHANGELOG.md](../CHANGELOG.md) 增加一条；
   涉及用户可见行为变化的版本，另写 `releases/<版本>.md`（照 1.0.9.1 的结构：为什么改、改动清单、行为对比、验证、回滚）。
3. 构建、签名、安装的命令统一写在 [TOOLING.md](TOOLING.md)，其他文档只引用，不重复维护。
4. 历史验收记录不删除，保留日期与结论；失效结论在文首标注或迁入“历史记录”。
