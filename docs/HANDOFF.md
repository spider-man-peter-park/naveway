# Naveway 跨 Mac 开发交接

**2026-12-28 已暂停。** 最后完整验证为第 411 轮，第 412 轮停在 F100 的取消回传。下次明确恢复后，优先重现并修复请求窗口的焦点问题。无需从第一条重新验收。

[109 项逐项进度](ACCEPTANCE-109.md) · [完整功能矩阵](FEATURE-MATRIX.md) · [构建说明](../README.md#build-from-source) · [回传协议](TRANSLATION-INTEGRATIONS.md#capture-request-urls)

## 本次同步范围

| 内容 | 交接说明 |
| --- | --- |
| 代码基线 | GitHub `main` 的 `0d749200` 加上本次同步的累积修改。新机器应使用包括本文的提交或其后续版本。 |
| 更新模块 | Naveway macOS 应用、翻译服务适配器、截屏与录制、文件清理、硬件及用量菜单、中文界面、权限提示、安装器和 macOS CI。 |
| 重点回归 | 菜单栏详情框关闭与重开、去重、中文切换、缺少权限时的引导、截屏与滚动选区隔离、原路径升级。 |
| 交付方式 | 带 Finder 拖放界面的 DMG 为主，ZIP 为辅。保留本机签名和归档校验流程。无服务端部署、数据库 DDL 或 DML，无必填的新环境变量。 |
| 本机资料 | Git 不携带钥匙串、系统权限、账号、用户历史、截图、测试接收器、构建目录或安装包。原机的 `build/validation/Naveway-local-progress-411.md` 和 `build/Latest/` 只用于本地追溯。 |

## 在另一台 Mac 上接手

新目录用下面的命令。已有项目先检查 `git status --short --branch`，有未提交修改先保留现场。工作区干净时可用 `git switch main` 和 `git pull --ff-only origin main`。用 `git log -1 --oneline` 与交接消息中的提交核对。

```sh
git clone --branch main https://github.com/spider-man-peter-park/naveway.git
cd naveway
git log -1 --oneline
xcrun swift --version
xcrun --show-sdk-path
python3 -m pip --version
./scripts/check-source.sh
./scripts/test.sh --no-parallel
```

应用最低 macOS 14，开发需要含 SwiftUI `@ViewState` 和 ScreenCaptureKit 录制接口的 SDK。CI 使用 Xcode 26.6。原机为 macOS 27.3.1、arm64、Swift 6.4.4。首次拉取 SwiftPM 依赖需能读取 CodexMeter，沿用 `Package.resolved` 锁定的 `dc5f877`。首次打包会下载三个按哈希固定的 Python 包到 `.build/dmg-tools`。

### 保持同一签名和安装路径

在新 Mac 上长期调试时，首次打包前运行一次 `bash scripts/setup-local-signing.sh`。它会在当前用户登录钥匙串创建或复用专用的 Naveway Local Development 身份。也可以通过 `NAVEWAY_SIGNING_IDENTITY` 选择已有签名身份。原机私钥不可导出，系统隐私授权不能通过 Git 迁移。按需要在新机首次使用时授权，后续保持签名、标识符 `io.github.spider-man-peter-park.naveway` 和 `build/Naveway.app` 路径不变。不要重置系统权限或同时启动多个副本。

```sh
./scripts/build-app.sh --archive-only
shasum -a 256 build/Naveway.dmg build/Naveway.zip
```

从本次构建输出中复制 DMG 对应的 64 位 SHA-256，执行第一行后粘贴并回车。先校验，应用正在运行时也可执行。

```sh
read -r NAVEWAY_DMG_SHA256
python3 scripts/install-app.py build/Naveway.dmg "$NAVEWAY_DMG_SHA256" --verify-only
```

确认没有录制或未保存内容，正常退出 Naveway，在同一终端安装并逐文件核对。使用 ZIP 时同时替换文件名和哈希。

```sh
python3 scripts/install-app.py build/Naveway.dmg "$NAVEWAY_DMG_SHA256"
python3 scripts/install-app.py build/Naveway.dmg "$NAVEWAY_DMG_SHA256" --verify-installed
open build/Naveway.app
```

## 恢复时从 F100 开始

1. 在已安装的固定版打开「截屏」工作区。用已注册独立回调协议的本地测试应用显示合成图文，按[协议示例](TRANSLATION-INTEGRATIONS.md#capture-request-urls)发出 `action=screenshot`，将示例回调换成受控接收器的协议。核对接收应用、标识符及路径。
2. 从「截屏请求」开始选区，在副屏按 Esc。第 412 轮观察到「截屏」工作区回到前台，请求窗口被挡住。通过「窗口 → 截屏请求」可找回显示已取消的请求。点「向应用返回状态」，接收器只收到原 `id` 和 `status=cancelled`，系统剪贴板变更计数未变。
3. 排查 `Sources/Naveway/CaptureText/ScreenCapture.swift` 的 `withNativeSelection`，关注隐藏和恢复 `NSApp.orderedWindows`、`previousKey` 的时序。再对照 `NavewayApp.swift` 的 `withScreenSelection`、`CaptureAutomationView.swift` 和 `CaptureAutomation.swift`。截图走 `.styledRegion`，OCR 走 `.system(.region)`。根因尚未确认。
4. 补充 `Tests/NavewayTests/CaptureAutomationTests.swift` 的回归覆盖。请求仍活跃时应回到同一请求，用户已切换应用或关闭请求时不抢焦点。分别在主副屏验证截图和 OCR 的取消、预览、重选和成功回传，检查旧预览失效、回调仅一次、取消不改剪贴板。成功路径会写系统剪贴板，只在可覆盖的测试环境中验证。

## 继续验收的顺序和边界

- 原始 109 项中已验收 22 项，剩余 87 项。先做可用设备上的 64 项，再按可用账号及设备处理仅需服务的 9 项和两者都需要的 14 项。自动测试、受控样例、实机、真实服务分别记录。每次按同一 F 编号同步更新清单与矩阵，只有剩余步骤全通过才计入已验收。
- **F171** 工作区图表已有验证，仍需用真实指针和键盘选中菜单栏 TPS 弹窗的数据点，切走、按 Esc、反复开关并观察响应。自动化找不到窗口或操作超时不足以判定应用卡死。重点检查 `CodexChartSelection.swift`、`MetricMenuPresentation.swift`。
- **F84、F85** 继续验证双轴全景、反向滚动、遮挡、固定边缘与换屏。原机两个显示器均为 2×，还需 1× 设备。旧版区域预览曾短暂显示其他应用，已取消且没有保存或复制。已加入原窗口隔离，回归时只用合成窗口。
- **F86、F98** 已验收。曾在真实滚动窗口确认内容改变时拒绝调整，恢复后底部增加 107 行，原区域逐像素不变。第 411 轮新增匹配失败后等待 180 毫秒复查一次，已做实图回放，后续可再用原生窗口复测。两次快速保存与手动导出内容一致，重名自动编号。
- 跟进菜单栏卡住时记录复现步骤、活动窗口和进程采样，避免将工具超时误判为应用挂起。清理类测试只用可丢弃的合成目录，避免动到用户文件。

## 最后一次完整验证

第 411 轮在原 Mac 上全量串行通过 **133 个套件、1,632 项测试，0 失败**，用时 65.611 秒。97 项专项和 1,068 项相关测试已包含在全量中。另完成两轮各 20 个视图、67 项回环检查、4 项识别检查和 6 组截屏诊断。

本机签名的 0.1.0 (1) DMG 和 ZIP 已验证，内含同一应用。原路径升级后签名和录屏授权保留，安装内容与归档一致。中英文各 3,263 个语言键，包含 54 个适配器。此结果对应原机本地构建，不代表另一台 Mac 或 GitHub CI 已验证，也未进行 Developer ID 公证或发布。
