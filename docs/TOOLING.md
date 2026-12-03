# 构建、合并、侧载签名与安装手册（Tooling）

本文记录本仓库（`carwithin-kove`）实际使用的工具链与命令，面向“改完代码 → CI 编译 → 侧载签名 → 装到 iPhone”的完整流程，以及上游合并的操作步骤。

> 所有命令均在 macOS（Apple Silicon）实测；CI 编译在 GitHub Actions `macos-15` 上完成。
> 主机没有安装 Xcode（只有 Command Line Tools），因此本地不能 `xcodebuild`，也**没有可用的 codesigning 身份**；iOS 编译与 IPA 签名都依赖 CI + Sideloadly。

---

## 1. 环境与前置检查

```bash
# 主机环境
sw_vers                      # macOS 版本
swift --version              # 仅用于语法检查；无 iOS SDK
xcodebuild -version          # 预期失败：requires Xcode

# GitHub CLI：需要 repo + workflow 权限
gh auth status

# 设备工具（首次安装）
brew install libimobiledevice ideviceinstaller

# 确认设备在线
idevice_id -l
```

本机限制（会直接影响自动化方式）：

| 限制 | 表现 | 应对 |
|---|---|---|
| 无 Xcode | `xcodebuild` 不可用、`swift test` 缺 `XCTest` | 编译交给 CI；本地只做 `swiftc -parse` |
| 无 codesigning 身份 | `security find-identity -v -p codesigning` 为 0 | 用 Sideloadly 的 Apple ID 签名 |
| 未授权辅助访问 | `osascript` 报 `-1728` | 不能脚本点击 Sideloadly GUI，改用 headless 队列（见 §6） |
| 未授权屏幕录制 | `screencapture` 失败 | 用日志/数据库/`ideviceinstaller` 验证结果 |

---

## 2. 版本号与工程文件

版本规则：`CFBundleShortVersionString` 用四段式 `1.0.7.x`，`CFBundleVersion` 每次 +1。

```bash
# 改版本
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString 1.0.7.2" App/Info.plist
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion 21" App/Info.plist

# 校验 plist 与 Swift 语法（不需要 iOS SDK）
plutil -lint App/Info.plist
swiftc -parse App/*.swift Sources/TDSCarKitCore/*.swift

# 新增/删除源文件后重新生成工程（会保留已有签名设置）
python3 Tools/generate_project.py

# 交叉检查工程引用是否齐全
ls App/*.swift | wc -l
grep -c 'path = "App/[^"]*\.swift"' TDSCarKit.xcodeproj/project.pbxproj
```

> `project.pbxproj` 是生成文件，冲突时不要手改：先取任一版本，再跑 `generate_project.py`。

---

## 3. 上游合并（以 v1.0.7 为例）

### 3.1 建立可合并的历史

fork 的历史与上游没有共同祖先，直接 `git merge v1.0.7` 会因 unrelated histories 产生全量 add/add 冲突。做法是先在 `v1.0.5` 上造一个“fork 快照”提交，再合并：

```bash
git remote add upstream https://github.com/xmz28/CarWithin.git
git fetch upstream --tags

git switch -c upgrade/1.0.7 v1.0.5
git read-tree -u --reset main          # 工作区/索引变成 fork 的树，HEAD 仍是 v1.0.5
git commit -m "chore: snapshot Kove fork tree for upstream 1.0.7 merge"
git merge v1.0.7
```

这样合并基是 `v1.0.5`，只会出现真实差异冲突。

### 3.2 冲突处理策略

实测：8 个非安卓文件、26 个冲突块。

| 文件 | 处理 |
|---|---|
| `App/ReceiverViewController.swift` | 并集：保留 `.kove` 分支；采用上游 `stop(keepVehicleNavigation:)`、`planDisplay` 新分支 |
| `App/ANTBMSController.swift`、`Sources/…/ANTBMSSessionStatistics.swift` | 取上游（骑行记录已进入上游主线） |
| `App/Localization/Localizable.xcstrings` | 取上游（fork 的键是其子集） |
| `App/CarPlayInfo.swift` | 上游 `viewArea` + 凯越 `koveSafeHeight` 叠加 |
| `App/Info.plist` | 版本号 + 保留定位说明 |
| `TDSCarKit.xcodeproj/project.pbxproj` | 重新生成，不手改 |
| `Tools/test_bms.sh` | 取上游 |

关键约束：

- **不要合并上游 `main` 里的 `android/`**：它比 `android-v1.0.7` 旧。合并后执行 `git checkout HEAD -- android` 保留本仓库的安卓树。
- `.kove` 的 `rawValue` 必须保持为 12（老用户已保存 `headUnitOutputV2 = 12`），上游新增模式整体后移一位。
- 脚本执行位冲突（`100644` vs `100755`）按上游统一为 `100644`。

### 3.3 收尾

```bash
git checkout HEAD -- android && git add android
python3 Tools/generate_project.py
plutil -lint App/Info.plist
git add -A && git commit          # 或 git merge --continue
```

合并进 `main`（两边历史无关）：

```bash
git switch main
git merge upgrade/1.0.7 --allow-unrelated-histories -X theirs
git push origin main
git tag -a v1.0.7.1 -m "merged upstream v1.0.7" && git push origin v1.0.7.1
```

---

## 4. CI 构建

工作流：`.github/workflows/build.yml`（iOS）、`.github/workflows/android.yml`（安卓）。

- iOS：push 到 `main` 或手动 `workflow_dispatch`；`xcodebuild -sdk iphoneos -configuration Release`，未签名 IPA。
- Android：push 到 `main` 且改动 `android/**`，或手动触发；`assembleDebug`。
- 两端产物都先落到本地 `dist/`，再上传 artifact 并强推到 `artifacts` / `android-artifacts` 分支。

### 4.1 产物命名与目录

命名沿用上游 `<产品>-<版本>-<限定>` 的写法，版本号从构件本身读（iOS `CFBundleShortVersionString`、Android `versionName`），由 CI 自动写进文件名，不手工改：

| 类型 | 文件名 | 生成位置 | 发布位置 |
|---|---|---|---|
| iOS 未签名（CI） | `CarWithin-<iOS版本>-unsigned.ipa` | `dist/ios/` | `artifacts` 分支根目录 |
| iOS 已注入配件身份 | `CarWithin-<iOS版本>-identity.ipa` | `dist/ios/` | 仅本机，不入库 |
| Android debug（CI） | `CarWithin-Android-<安卓版本>-debug.apk` | `dist/android/` | `android-artifacts` 分支根目录 |
| Android release（本地） | `CarWithin-Android-<安卓版本>.apk` | `dist/android/` | 仅本机，不入库 |

- `<iOS版本>` 形如 `1.0.9.1`（四段，跟随上游主版本 + 本分支补丁号），`<安卓版本>` 形如 `1.0.7-kove9`。
- 示例：`CarWithin-1.0.9.1-unsigned.ipa`、`CarWithin-Android-1.0.7-kove9-debug.apk`。
- `dist/` 已进 `.gitignore`，仓库不存二进制；历史版本查两个 `*-artifacts` 分支。
- 分支根目录保持平铺单文件（不带子目录），这样才能 `git show origin/<分支>:<文件名>` 直接取。
- `identity` 表示已注入 `certificate.p7b` / `leaf.cer` / `private.x963`，**代码仍未签名**，装之前仍要用 Sideloadly 签名。

```bash
REPO=xxjtong/carwithin-kove

# 手动触发（分支必须是已推送的分支）
gh workflow run build.yml -R "$REPO" --ref main

# 查看/等待
gh run list --workflow=build.yml -R "$REPO" --limit 3
gh run watch <run-id> -R "$REPO" --exit-status --interval 15

# 下载产物（artifact 名带版本号，先看一眼最新版）
gh run download <run-id> -R "$REPO" -n CarWithin-1.0.9.1-unsigned -D dist/ios

# 或直接从 artifacts 分支取（文件名同 CI 产物）
git fetch origin artifacts
VER=1.0.9.1
git show "origin/artifacts:CarWithin-${VER}-unsigned.ipa" > "dist/ios/CarWithin-${VER}-unsigned.ipa"
```

`-R` 必须显式指定仓库：本机同时配置了 `origin`（fork）与 `upstream`，`gh` 可能默认选到 `xmz28/CarWithin`。

CI 失败时：

```bash
gh run view <run-id> -R "$REPO" --log-failed | tail -60
gh run view <run-id> -R "$REPO" --job=<job-id> --log | grep -nE "error:|warning:" | head
```

### 产物校验

```bash
VER=1.0.9.1
unzip -q "dist/ios/CarWithin-${VER}-unsigned.ipa" -d /tmp/ipa/root
APP=/tmp/ipa/root/Payload/TDSCarKit.app
/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" -c "Print :CFBundleVersion" \
  -c "Print :CFBundleIdentifier" "$APP/Info.plist"

# 确认凯越代码在二进制里（中文字面量用 Python 搜 UTF-8）
python3 - <<'PY'
import pathlib
b = pathlib.Path('/tmp/ipa/root/Payload/TDSCarKit.app/TDSCarKit').read_bytes()
for s in ['MIRROR_START', '凯越 800X 硬汉', '11113']:
    print(s, b.count(s.encode()))
PY
```

---

## 5. 注入配件认证（CarPlay 必需）

CI 产物**不含**配件认证文件。需要从官方 IPA 或上一版已安装 IPA 中取：

- `certificate.p7b`
- `leaf.cer`
- `private.x963`

```bash
VER=1.0.9.1
unzip -q "dist/ios/CarWithin-${VER}-unsigned.ipa" -d /tmp/ipa/root2
APP=/tmp/ipa/root2/Payload/TDSCarKit.app
cp identity/certificate.p7b identity/leaf.cer identity/private.x963 "$APP/"
(cd /tmp/ipa/root2 && zip -qry "../CarWithin-${VER}-identity.ipa" Payload)
mkdir -p dist/ios && mv "/tmp/ipa/CarWithin-${VER}-identity.ipa" dist/ios/

# 校验
unzip -l "dist/ios/CarWithin-${VER}-identity.ipa" | grep -E "certificate.p7b|leaf.cer|private.x963"
openssl x509 -inform DER -in identity/leaf.cer -noout -subject -dates
# 期望：O=Apple Inc., OU=Apple Accessories；有效期到 2049
```

> 身份文件、IPA、pcap、H.264 样本都不要提交仓库（`.gitignore` 已覆盖常见后缀）。

---

## 6. 侧载签名与安装（Sideloadly）

签名用的是 Sideloadly 已登录的 Apple ID 会话与本地证书；免费账号有效期约 7 天，Sideloadly 会自动续签。

### 6.1 图形界面（推荐，需要人工点一次）

```bash
open -a /Applications/Sideloadly.app "dist/ios/CarWithin-1.0.9.1-identity.ipa"
```

在窗口里确认设备与 Apple ID，点 **Start**。日志出现 `Installing: 100% InstallComplete`、`Processing succeeded` 即完成。

### 6.2 Headless 队列（GUI 无法自动化时）

Sideloadly 是单实例应用，支持无界面入队：

```bash
/Applications/Sideloadly.app/Contents/MacOS/Sideloadly --silent --enqueue <installation_id>
```

它读取 `~/Library/Application Support/sideloadly/installations.db` 里的安装记录。要装新 IPA，需要先把新文件登记进库：

```bash
DB="$HOME/Library/Application Support/sideloadly/installations.db"
IPA="dist/ios/CarWithin-1.0.9.1-identity.ipa"
MD5=$(md5 -q "$IPA"); SIZE=$(stat -f%z "$IPA")
cp "$IPA" "$HOME/Library/Caches/sideloadly/$MD5.ipa"

# 1) 登记 IPA（stored_name = md5.ipa，hash = md5 原始 16 字节）
sqlite3 "$DB" "INSERT INTO stored_files
  (created_at,updated_at,deleted_at,stored_name,nickname,ext,size,hash,uncached_path)
  SELECT created_at,updated_at,deleted_at,'$MD5.ipa','<显示名>','.ipa',$SIZE,X'$MD5',''
  FROM stored_files WHERE id=<任一已有记录>;"

# 2) 复用已有安装记录（同一设备 + 同一 Bundle ID，受唯一约束限制）
sqlite3 "$DB" "UPDATE installations SET ipa_id=(SELECT max(id) FROM stored_files),
  version='<新版本>', last_error='', failures_count=0 WHERE id=<installation_id>;"

# 3) 标记为待入队（enqueued_at / enqueue_token 都要非零，否则会被 Ignoring）
TS=$(python3 -c "import datetime;print(datetime.datetime.now().astimezone().strftime('%Y-%m-%d %H:%M:%S.%f+08:00'))")
TOK=$(python3 -c "import uuid;print(uuid.uuid4().hex)")
sqlite3 "$DB" "UPDATE installations SET enqueued_at='$TS', enqueue_token='$TOK' WHERE id=<installation_id>;"

# 4) 停止已有实例后入队（单实例，先 pkill 再启动）
pkill -f "MacOS/Sideloadly"; sleep 2
/Applications/Sideloadly.app/Contents/MacOS/Sideloadly --silent --enqueue <installation_id> \
  > /tmp/sideload.log 2>&1 &
tail -f /tmp/sideload.log
```

日志顺序：`Packing → Connecting → Uploading → Installing → InstallComplete → Processing succeeded`。

注意事项：

- 修改数据库前先备份 `installations.db`；这是对 Sideloadly 内部库的非官方操作，仅建议在“已有可用安装记录”的机器上更新版本时使用。
- 首次安装/换 Bundle ID/换 Apple ID 时不要用这套流程，直接用 GUI。
- 记录里的 `final_bundle_id` 会带 Sideloadly 追加的团队后缀（本机实测为 `com.hanlinzhou.SameDeviceCarPlayPoC.K33RK685M7`），覆盖升级时要沿用同一后缀，否则会变成两个 App。
- 只有一个安装记录时也受唯一约束：`(device_udid, final_bundle_id, one_off, installation_token)`，因此新版本要复用原记录而不是新增。

### 6.3 安装结果验证

```bash
idevice_id -l                                   # 设备 UDID
ideviceinfo | head                              # 激活状态
ideviceinstaller list --user -b <bundle-id>     # 版本/名称
# 例：com.hanlinzhou.SameDeviceCarPlayPoC.K33RK685M7, "1.0.7.2", "CarWithin"
```

`ideviceinstaller 1.2.0` 使用子命令 `list`，旧的 `-l` 会报 invalid option。

### 6.4 常见问题

| 现象 | 原因 | 处理 |
|---|---|---|
| `osascript ... -1728` | 未授予辅助访问 | 用 §6.2 headless 队列，或手动点 GUI |
| 日志 `Ignoring <id>` | 记录未被标记入队 | 设置 `enqueued_at` + `enqueue_token` 后重试 |
| 启动即 `bind: address already in use` | 已有实例占用 28811 | 正常：新实例会把请求转给运行中的实例 |
| 免费签名过期 | 7 天 TTL | 保持 Sideloadly daemon 运行自动续签，或重新入队 |
| 设备不出现 | 未解锁/未信任/未开开发者模式 | 解锁并信任电脑，确认 `idevice_id -l` |

### 6.5 自动续签

Sideloadly 安装成功后会保留一个 headless 守护进程（命令形如
`Sideloadly --silent --enqueue <id>`），按 `known_ttl`（免费账号 7 天）在到期前自动重签。
不要随意结束它；如果被结束，重新执行一次 §6.2 的入队即可。

> 免费账号的证书与描述文件 7 天过期，期间不需要重新操作；过期后 App 会无法启动，需重新签名安装。

---

## 7. Android 构建、签名与安装

Android 侧独立于 iOS：Gradle 本地构建，APK 直接安装，无需签名服务。

### 7.1 环境

```bash
# JDK 21（CI 使用 temurin 21）
java -version

# Android SDK：platform 37.0 + build-tools 36.0.0（也可用 37.0.0）
export ANDROID_HOME="$HOME/android-sdk"
export PATH="$ANDROID_HOME/platform-tools:$ANDROID_HOME/cmdline-tools/latest/bin:$PATH"
sdkmanager --list_installed | grep -E "platforms;android-3[67]|build-tools;3[67]"
```

> AGP 9.2.1 默认要求 build-tools **36.0.0**；只装 37.0.0 会报
> `Failed to find Build Tools revision 36.0.0`。

### 7.2 构建

```bash
cd android
./gradlew --no-daemon assembleDebug
# 产物：app/build/outputs/apk/debug/app-debug.apk

./gradlew --no-daemon assembleRelease
# 产物：app/build/outputs/apk/release/app-release.apk（本地 keystore 签名）
```

版本核对：

```bash
grep -n "versionCode\|versionName" android/app/build.gradle.kts
"$ANDROID_HOME"/build-tools/36.0.0/aapt2 dump badging app-release.apk | head -3
```

### 7.3 安装与联调

```bash
adb devices
adb install -r app-debug.apk
# debug 与 release 签名不同：从 debug 换 release 先 adb uninstall com.xmz28.carwithin

# 假车机（Mac）：监听 21111/21113
python3 Tools/kove/mac_headunit/fake_headunit.py --video-port 21111 --control-port 21113 --h264-out /tmp/kove.h264
adb reverse tcp:11111 tcp:21111
adb reverse tcp:11113 tcp:21113
# debug App：输出设置 → 车机地址（调试）→ 127.0.0.1
```

### 7.4 CI 与产物

```bash
REPO=xxjtong/carwithin-kove
gh run list --workflow=android.yml -R "$REPO" --limit 3
gh workflow run android.yml -R "$REPO" --ref main
gh run download <run-id> -R "$REPO" -n CarWithin-Android-1.0.7-kove9-debug -D dist/android
```

- `android.yml`：Ubuntu + JDK 21 + SDK 37 + build-tools 36.0.0，执行 `assembleDebug`；
- APK 命名 `CarWithin-Android-<versionName>-debug.apk`，落到 `dist/android/`，上传 artifact 并强推到 `android-artifacts` 分支；
- release 包由本地 Gradle 构建（keystore 在 `工具/CarWithin/android/keys/`，不入库）。

### 7.5 常见问题

| 现象 | 原因 | 处理 |
|---|---|---|
| `Failed to find Build Tools revision 36.0.0` | 只装了 37.0.0 | `sdkmanager "build-tools;36.0.0"` |
| `INSTALL_FAILED_UPDATE_INCOMPATIBLE` | debug/release 签名不同 | `adb uninstall` 后重装 |
| 假车机收不到画面 | 端口未反向映射 / 地址未改 | 检查 `adb reverse --list` 与 debug 车机地址 |
| CarWith 无画面 | 缺 CarLife+ 组件 | 安装 `com.baidu.carlife.xiaomi` |
| Gradle 下载慢 | 网络 | 配置镜像或重试；CI 不受影响 |

---

## 8. 发布检查清单

- [ ] `App/Info.plist` 版本/Build 已递增
- [ ] `plutil -lint`、`swiftc -parse` 通过
- [ ] `generate_project.py` 已运行，工程引用齐全
- [ ] CI `build.yml` 绿
- [ ] IPA 内版本与二进制凯越关键字核对
- [ ] 配件认证三个文件已注入
- [ ] `ideviceinstaller list` 显示新版本
- [ ] 真机：出画、安全区、天气、自动启停、测试图、日志

---

## 9. 命令速查

```bash
REPO=xxjtong/carwithin-kove

# 构建
gh workflow run build.yml -R "$REPO" --ref main
gh run watch <id> -R "$REPO" --exit-status
gh run download <id> -R "$REPO" -n CarWithin-1.0.9.1-unsigned -D dist/ios

# 校验
plutil -lint App/Info.plist
swiftc -parse App/*.swift Sources/TDSCarKitCore/*.swift
/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" <app>/Info.plist

# 工程
python3 Tools/generate_project.py

# 设备
idevice_id -l
ideviceinstaller list --user -b <bundle-id>

# 签名入队
/Applications/Sideloadly.app/Contents/MacOS/Sideloadly --silent --enqueue <id>
log stream --predicate 'process == "Sideloadly"'   # 可选：系统日志

# Android
cd android && ./gradlew assembleDebug
adb install -r app/build/outputs/apk/debug/app-debug.apk
python3 Tools/kove/mac_headunit/fake_headunit.py --video-port 21111 --control-port 21113
adb reverse tcp:11111 tcp:21111 && adb reverse tcp:11113 tcp:21113
```
