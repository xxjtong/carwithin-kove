# 凯越资料索引（已脱敏）

本目录收录凯越 800X 投屏逆向、验证和方案评估的全部文档。涉及设备凭证的内容已脱敏。

| 文件 | 内容 |
|---|---|
| [01-protocol-reverse-summary.md](01-protocol-reverse-summary.md) | 早期协议逆向摘要（BLE/端口/帧格式/编码） |
| [02-carwithin-assessment.md](02-carwithin-assessment.md) | CarWithin 适配评估、方案 B 工作量 |
| [03-mac-capture-plan.md](03-mac-capture-plan.md) | Mac 冒充车机、抓包矩阵与风险 |
| [04-firmware-download.md](04-firmware-download.md) | 仪表固件下载/OTA 接口分析 |
| [05-instrument-os.md](05-instrument-os.md) | 仪表是 FreeRTOS + AWTK 的证据 |
| [06-protocol-materials.md](06-protocol-materials.md) | 可继续评估协议的资料来源 |
| [07-qr-analysis-sanitized.md](07-qr-analysis-sanitized.md) | 仪表二维码字段解析（凭证已脱敏） |
| [08-real-session-capture.md](08-real-session-capture.md) | iPhone→车机真实会话抓包分析 |
| [09-custom-sender-validation.md](09-custom-sender-validation.md) | 不依赖凯越 App 的发送端验证 |
| [plan-a-operation-manual.md](plan-a-operation-manual.md) | 方案 A（CarPlay + 凯越 App 镜像）操作手册 |
| [plan-a-troubleshooting.md](plan-a-troubleshooting.md) | 方案 A 故障排查 |
| [plan-a-checklist.csv](plan-a-checklist.csv) | 方案 A 验证清单 |
| [quick-guide.html](quick-guide.html) | iPhone 一页式快速指引（脱敏版） |
| [10-track-data-analysis.md](10-track-data-analysis.md) | 机车轨迹点获取分析：API、登录、坐标系统、导出脚本 |

## 未收录的文件

以下文件**没有**上传到仓库：

- `证据/`：pcap、H.264、CarPlay/导航截图——包含位置和屏幕内容，且体积大；
- 仪表二维码照片、测试二维码 PNG——包含 Wi-Fi 密码/MAC/activeKey；
- `base.apk.1`、`GaugeUpdater...apk`、仪表 `update.bin`——体积大/厂商固件；
- CarWithin 签名 IPA、配件认证文件 `certificate.p7b`/`leaf.cer`/`private.x963`。

这些资料保留在本地；如确需共享，建议使用私有 release/加密存储，不要提交到 git。

## 相关工具

- `Tools/kove/`：发送端、端口探测、BLE 扫描、二维码生成；
- `Tools/kove/mac_headunit/`：假车机（TCP + BLE）源码与说明。
