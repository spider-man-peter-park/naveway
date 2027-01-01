# Naveway 跨 Mac 开发交接

**2027-01-01 复核 76 项，原测试版新增通过 F29。** 原始 109 项累计通过 34 项，剩余 75 项。10 次本地修复涉及 24 项。原路径更新因签名要求不兼容而停止，固定版仍为 `d5579bc`，未包含后续修复。

[固定版复核](ACCEPTANCE-FIXED-76.md) · [前轮 76 项记录](ACCEPTANCE-76.md) · [78 项记录](ACCEPTANCE-78.md) · [79 项记录](ACCEPTANCE-79.md) · [83 项记录](ACCEPTANCE-83.md) · [109 项逐项进度](ACCEPTANCE-109.md) · [完整功能矩阵](FEATURE-MATRIX.md) · [87 项记录](ACCEPTANCE-87.md) · [构建说明](../README.md#build-from-source) · [回传协议](TRANSLATION-INTEGRATIONS.md#capture-request-urls)

## 当前代码与上轮同步范围

| 内容 | 交接说明 |
| --- | --- |
| 代码基线 | `codex/fixed-app-review` 从 `codex/acceptance-76` 的 `1009d86` 继续。修复及测试截至 `92bb83e`。包含 GitHub `main` 的 `710052f`。未推送。 |
| 本轮改动 | 原路径更新校验、选区读取、流式翻译与本地插件迁移、二维码换行、双向滚动、截图与录制交付、重复项、额度提醒和悬浮窗。 |
| 重点回归 | F151 固定版仍可能将异常备份列为可选，F119 旧照片翻页可能漏项。F24 快捷键无可见响应，F19 未验证改变宽度后重开，F67 反向切换后未确认窗口。保留旧版证据和待验状态。 |
| 交付和权限 | 本地提交、增量 Git 文件、逐项清单与复核证据。界面只用原应用，没有新安装、重签原包或申请额外权限。无数据库、服务器或系统授权变更。 |
| 本机资料 | Git 不携带钥匙串、系统权限、账号、用户历史、截图、测试接收器、构建目录或安装包。原机的 `build/validation/Naveway-local-progress-411.md` 和 `build/Latest/` 只用于本地追溯。 |

## 在另一台 Mac 上接手

要接续这次未推送的修复，在已有 `710052f` 的 Git 仓库内，从与验收记录一起交付的增量文件导入独立本地分支。先核对当前分支和工作区。下面的命令假定文件位于仓库的上一级目录。

```sh
git status --short --branch
git bundle verify ../Naveway-76-update.bundle
git fetch ../Naveway-76-update.bundle refs/heads/codex/fixed-app-review:refs/heads/codex/fixed-app-review
git switch codex/fixed-app-review
git log -1 --oneline
```

如已在本地 `codex/fixed-app-review` 上，直接核对现有提交即可。下列从 GitHub 克隆的命令只获取远端基线。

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

### 另一台 Mac 的打包说明

本机只沿用 `build/Acceptance87ReviewedApp/Naveway.app`。`--verify-update` 和 `--update-existing` 均在替换前停止。原有 ad hoc 指定要求与本次构建不同，不能用路径或包名保证授权连续。详情见[签名与校验记录](ACCEPTANCE-FIXED-76.md)。本机未执行下方其他环境的独立安装流程。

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

## F100 跨应用截图与 OCR 回传

第 412 轮在副屏按 Esc 后，工作区盖住了仍能回传取消状态的请求窗口。前轮在单屏测试程序中让工作区在选区启动前获得焦点，复现了同样的遮挡。未确认原机触发窗口切换的具体原因。

`CaptureAutomationView` 通过视图定位发起请求的窗口，单独隐藏它，在其他窗口恢复后核对本次选区的令牌和窗口。切走应用时只恢复可见性。在此前固定版中，截图用自定义选区，OCR 用系统选区，二者不再需要调用 `NSApp.activate()` 回到请求。截图预览复用 `CapturePreviewArea`，紧凑窗口也至少保留 158 点高度。

单屏测试程序中，截图按 Esc、OCR 中止系统选区子进程后，请求窗口均排在工作区前面。两次取消各收到一次仅含 `id` 和 `status=cancelled` 的回调，系统剪贴板变更计数未变。离线检查用两张不同的合成图验证截图和 OCR 重选，旧令牌失效，独立剪贴板只收到第二次结果。回归测试见 `Tests/NavewayTests/CaptureAutomationTests.swift`。

后续修复了抛出取消异常时回传失败的问题。系统取消、Swift 任务取消与用户取消均进入 `cancelled` 状态，忽略取消后迟到的截图或识别结果。真实错误仍进入失败状态。

前轮在已授权的固定版上复测。首次试发缺回调记录，未计入。随后主屏截图真实按 Esc，OCR 通过中止选区子进程模拟取消。两个已完成的请求各收到一次取消回调，均未改剪贴板。源码 `7871181` 让外部 OCR 请求也使用应用内选区，关闭请求时取消选择和识别，迟到的结果被丢弃。在 8 组私有剪贴板用例中，修复后的会话与固定版 OCR 进程配合，重选后只交接第二次结果，取消不写入剪贴板，交接失败后能重试，内容更新后会停止重试。其中 6 次由独立命令行进程接收，2 次保护更新后的内容。模拟选区和接收应用的启动，尚未在签名应用内完整复验。

完整验收还需覆盖以下步骤。

1. 打开「截屏」工作区。用已注册独立回调协议的本地测试应用显示合成图文，按[协议示例](TRANSLATION-INTEGRATIONS.md#capture-request-urls)分别发出 `action=screenshot` 和 `action=ocr`，核对接收应用、标识符及路径。
2. 分别在主副屏按 Esc，确认回到同一请求并可直接返回取消状态。另测切换应用、关闭请求，不应抢焦点或重开旧窗口。
3. 在可覆盖系统剪贴板的测试环境中实际拖选、预览、重选并成功回传。核对预览可读性、仅一次回调和最终图文内容。

## 继续验收的顺序和边界

- 原始 109 项还有 55 项只需实机或环境，12 项只需账号或服务，8 项两者都需要。按同一 F 编号更新总表和矩阵，保留未满足的条件。
- **F16、F20、F21** 已在 TextEdit 或系统翻译资源中核对。**F32** 的文件选择与预览沿用固定版证据，钥匙串通过修复后的源码验证，临时合成条目已清除。
- **F37、F39、F44** 分别保留真实本机推理或在线服务要求。**F130、F131** 已在原版复现麦克风活动漏报，修复后的观察器已通过真实输入状态检查，界面待复测。
- **F28、F73** 已验收。合成历史和收藏按查询范围导出。透明贴图外观、快捷键录入与关闭均已实测。
- **F171、F176** 已验收。固定版 TPS 弹窗完成指针、拖动与方向键验证。Cursor 及 DeepSeek Harness 分别与独立 CodexMeter 对照一致。**F177**、**F182** 仍需核对实体菜单栏的点击、样式和实时读数。**F169** 还需睡眠恢复和 VoiceOver 导航。
- **F84、F85** 继续验证双轴全景、反向滚动、遮挡、固定边缘与换屏。原机两个显示器均为 2×，还需 1× 设备。旧版区域预览曾短暂显示其他应用，已取消且没有保存或复制。已加入原窗口隔离，回归时只用合成窗口。
- **F86、F98** 已验收。曾在真实滚动窗口确认内容改变时拒绝调整，恢复后底部增加 107 行，原区域逐像素不变。第 411 轮新增匹配失败后等待 180 毫秒复查一次，已做实图回放，后续可再用原生窗口复测。两次快速保存与手动导出内容一致，重名自动编号。
- 跟进菜单栏卡住时记录复现步骤、活动窗口和进程采样，避免将工具超时误判为应用挂起。清理类测试只用可丢弃的合成目录，避免动到用户文件。

## 固定测试版复核后的验证

原版完成两次独立框选，连续识别三行文字及二维码，复制、清空和粘贴一致。再次框选按 Esc 保留内容，F29 已通过。单屏上 6 项截图诊断通过。自动锁屏后未继续桌面交互。

`92bb83e` 在调试、区分大小写的临时卷、优化构建上各通过 1,846 项，均为 136 个套件，零失败和跳过。较上轮新增 24 项。独立滚动对照共 117,600 组。详见[逐项结果](ACCEPTANCE-FIXED-76.md)。

## 前轮 76 项复核后的验证

源码及测试 `aaa87da`。4 轮回归各 1,822 项、136 个套件，0 失败、0 跳过，包含区分大小写的临时卷与优化构建。新增 52 项，保留上轮 1,770 项。原版仍为 `d5579bc`，89 个文件哈希一致。见[逐项记录](ACCEPTANCE-76.md)。

本轮确定 F146 的 Finder 定位、F33 的 Apple Events 实际返回和手动取消再试、F169 的点选与向右导航。以上项目仍有 Sketch、编辑器慢请求、唤醒和辅助功能等未覆盖步骤。F119 只操作合成图库索引，F151 只检查临时存储。原测试版没有本轮修复。

本机两块显示器均为 2×，没有完整 Xcode、Sketch、Ollama 或 LM Studio。未新增授权或接入真实服务。TextEdit 的 `Naveway76-Delay.txt` 测试文档可能仍打开，未能确认窗口身份。Vision 首次连续识别超时，追踪后连续 6 轮及最终独立复跑均通过。

## 前轮 78 项复核后的验证

F75 用逗号和句点在两块屏幕分别回看，重新贴出二维码。F97 在实际复制及贴图成功、保存失败后只重试保存，剪贴板和贴图没有重复。F47 原版固定服务管理页和单独重试通过，外部账号仍待验证。

原版在 F124 勾选两个原件后显示“移动 0 个”。只点了取消。源码修复并验证确认页、内容校验和重开行为，待在具备条件的环境复测。F118 用原生拖放协议核对了两套视图，仍需从 Finder 真实拖入。F22 实测两行翻译出错后恢复，重试时沿用第一次识别。

本地 21 次修复提交。四轮串行回归各 **1,770 个测试、136 个套件**，全部通过。新增 46 个用例，包含上游的 7 个。原应用的 89 个文件校验一致。所有本轮修复都需区分源码结果与原版表现。见[逐项记录](ACCEPTANCE-78.md)。

## 前轮 79 项复核后的验证

原测试版实测中文组词、Esc 撤销、Return 分步提交、语言交换、收藏和快速 OCR 快捷键。F18 通过。固定版双服务并发、503 后单独重试、推理显示与复制使用本机回环服务。F118 选择两个目录后的结果正确，仍缺 Finder 拖入。F47 实测固定服务和重试，外部服务账号待验。

源码共 27 次修复提交。两轮串行回归各 **1,724 个测试、133 个套件**，均无失败和跳过。与前轮对比新增 42 个测试。原测试版 89 个文件校验一致，签名验证通过。未追加权限、下载模型或读取账号凭据。新版逻辑需结合[逐项复验条件](ACCEPTANCE-79.md)核对。

## 前轮 83 项复核后的验证

源码解析和双语目录语法检查通过。全量串行回归两次各 **133 个套件、1,682 项测试**，失败与跳过均为 0。固定版 89 个文件的哈希不变，严格签名校验通过。独立启动后录屏和通知权限已确认，辅助功能范围限于指定目标应用。6 项截图诊断通过。详见[83 项逐项记录](ACCEPTANCE-83.md)。

## 前轮 87 项复核时的验证

`./scripts/check-source.sh` 通过。`./scripts/test.sh --no-parallel` 连续两轮各通过 **133 个套件、1,648 项测试**。详见[逐项记录](ACCEPTANCE-87.md)。

`./scripts/build-app.sh --archive-only build/Acceptance87Reviewed` 生成 DMG 和 ZIP。隔离安装、两种格式的 `--verify-installed`、同一临时签名包重装、签名及资源检查均通过。校验两个不同的临时签名旧包时均正确拒绝，原文件未变。要持续升级不同构建仍需稳定签名身份。未覆盖 `build/Naveway.app`，也未变更钥匙串或系统权限。

两块 2× 显示器上下排列时，从终端直接启动签名程序，六项测试窗口诊断均通过。当时尚未确认独立启动的应用录屏权限，本轮已确认。F88、F89、F90、F101 的合成录制与回传连续 20 轮通过，仍需真实设备和跨应用手动操作。

## 恢复开发时的 F100 验证

macOS 27.3.1、arm64、Swift 6.4.4。首轮全量测试期间，系统编译 Vision 模型时一项文字识别测试超时。该项单独复测通过，补充截图预览测试后，`./scripts/test.sh --no-parallel` 连续两次全量通过 **133 个套件、1,637 项测试**。保留原有识别超时限制。

当时使用 `./scripts/build-app.sh --archive-only build/F100` 生成的 DMG 与 ZIP 已通过首次安装校验。两份应用的 102 个文件及目录项一致，含 54 个适配器。本机 12 月 2 日的旧版和 F100 测试包均为临时签名，原路径升级的签名连续性检查未通过。旧版应用、钥匙串和系统权限均未更改。

## 原机验证记录

第 411 轮在原 Mac 上全量串行通过 **133 个套件、1,632 项测试，0 失败**，用时 65.611 秒。97 项专项和 1,068 项相关测试已包含在全量中。另完成两轮各 20 个视图、67 项回环检查、4 项识别检查和 6 组截屏诊断。

本机签名的 0.1.0 (1) DMG 和 ZIP 已验证，内含同一应用。原路径升级后签名和录屏授权保留，安装内容与归档一致。中英文各 3,263 个语言键，包含 54 个适配器。此结果对应原机本地构建，不代表另一台 Mac 或 GitHub CI 已验证，也未进行 Developer ID 公证或发布。
