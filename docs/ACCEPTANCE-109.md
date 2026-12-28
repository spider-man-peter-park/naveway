# Naveway 原始 109 项验收清单

[开发交接](HANDOFF.md) · [完整功能矩阵](FEATURE-MATRIX.md)

2026-12-28 暂停时的进度。范围固定为第 352 轮留下的 109 项，按第 411 轮记录汇总，另补第 412 轮 F100 的取消回传结果。矩阵里原本已验收的另外 22 项不计入此表。

**已验收 22 项，剩余 87 项。** 其中 64 项只待实机或设备，9 项只待服务或账号，14 项两类都需要。已有证据只表示对应步骤曾经执行过。原生操作包含用辅助功能操作的场景，具体操作方式见矩阵。仍需实际设备、指针、键盘或真实服务的步骤应单独复核。

每个 F 编号对应交接时功能矩阵的文件行号。点击名称可查看该行的实现与证据。如果以后调整矩阵行序，请同步调整链接，核对功能名称后再更新验收结果。

| 范围 | 原始条数 | 已验收 | 仅实机 | 仅账号 | 两者均待验 | 合计待验 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Bob 1.21.3 | 31 | 0 | 13 | 8 | 10 | 31 |
| Longshot 1.5.3 | 35 | 9 | 26 | 0 | 0 | 26 |
| 腾讯 Lemon 5.1.13 | 25 | 7 | 18 | 0 | 0 | 18 |
| CodexMeter dc5f877 | 18 | 6 | 7 | 1 | 4 | 12 |
| 合计 | 109 | 22 | 64 | 9 | 14 | 87 |

## Bob 1.21.3

| 功能及证据 | 当前状态 | 已有证据 | 剩余步骤或原始验收内容 |
| --- | --- | --- | --- |
| [F15 跨应用划词翻译](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L15) | 待验实机 | 自动测试、受控样例 | 在 TextEdit、浏览器和浮窗中用菜单和快捷键选词，核对焦点、外部点击、Esc 和按键冲突。 |
| [F16 核对译文并替换原选区](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L16) | 待验实机 | 自动测试、受控样例 | 从另一款编辑器开始选词，检查译文并将内容替换回原处。 |
| [F17 输入、剪贴板与截图翻译](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L17) | 待验实机 | 自动测试、受控样例 | 检查截图按钮替换草稿的确认、多种快捷入口、框选取消和复制后的焦点和已安装语言的翻译，检查 Script Editor、PopClip、Raycast。 |
| [F18 快速翻译与快速 OCR 键盘操作](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L18) | 待验实机 | 自动测试、受控样例、原生操作 | 使用固定版和真实输入法，核对组词过程、语言选择与交换、字号变化和译文收藏。 |
| [F19 快速窗口位置与宽度](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L19) | 待验实机 | 自动测试、受控样例、原生操作 | 手动拖动宽度、重新打开并用键盘输入。核对 Script Editor 调用和菜单栏图标下方的打开位置。 |
| [F20 第一语言与第二语言切换](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L20) | 待验实机 | 自动测试、受控样例 | 在固定版切换首选和备选语言，验证静默替换。 |
| [F21 检查与下载 Apple 翻译语言](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L21) | 待验实机 | 自动测试、受控样例 | 检查 Apple 语言下载确认框及安装后的状态。 |
| [F22 原图翻译与分步重试](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L22) | 待验实机与账号 | 自动测试、受控样例、原生操作 | 验证真实屏幕输入和恢复按钮，用 DeepL、已配置文字翻译服务和 Tencent Cloud Pro、Lite 模式核对原图翻译。 |
| [F23 截图翻译选择 OCR 服务](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L23) | 待验实机与账号 | 自动测试、受控样例 | 在设置中选择识别服务，验证屏幕框选、取消和已配置服务识别。 |
| [F24 点击窗口或拖选识别范围](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L24) | 待验实机 | 自动测试、受控样例 | 在实体显示器上用快捷键选择窗口或框选区域，核对内容、焦点和取消操作。 |
| [F26 朗读原文与译文](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L26) | 待验实机与账号 | 自动测试、受控样例 | 在固定版快速翻译、翻译工作区和服务对比中实按 ⇧⌘L，试听原文与译文，并核对已配置的语音服务。 |
| [F27 配置翻译服务与凭据](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L27) | 待验实机与账号 | 自动测试、受控样例 | 验证 Apple 语言下载、经代理调用已授权的在线服务以及失效密钥处理。 |
| [F28 历史记录与收藏](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L28) | 待验实机 | 自动测试、受控样例 | 检查翻译历史按钮、收藏右键菜单、搜索筛选导出、阅读快捷键和保存对话框。 |
| [F29 连续识别、剪贴板 OCR 与条码](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L29) | 待验实机 | 自动测试、受控样例、原生操作 | 连续框选两次，验证追加、复制和从截屏控件识别条码。 |
| [F30 腾讯云旧版图片识别](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L30) | 待验账号 | 自动测试、受控样例 | 用仍有旧接口权限的 Tencent Cloud 账号验证图片翻译。 |
| [F31 复用腾讯云 TextTranslate 账号](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L31) | 待验账号 | 自动测试、受控样例、原生操作 | 用具备旧接口权限的账号核对现有 Tencent Cloud 文字翻译凭据复用。 |
| [F32 迁移偏好设置和已安装服务](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L32) | 待验实机 | 自动测试、受控样例 | 验证文件选择、恢复前的预览和可选的钥匙串迁移。 |
| [F33 Apple Events 与 Finder 服务](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L33) | 待验实机 | 自动测试、受控样例、原生操作 | 核对自动化调用返回的译文，以及静默翻译的进度、取消和焦点变化。 |
| [F34 商业翻译、OCR 与语音接口](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L34) | 待验账号 | 自动测试、受控样例 | 实测商业服务的接口、模型、语音可用性及计费。 |
| [F35 托管模型翻译](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L35) | 待验账号 | 自动测试、受控样例 | 逐个核对已部署模型、凭据、流式返回和计费。 |
| [F36 区域账号与公共 Index-Translate](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L36) | 待验账号 | 自动测试、受控样例、原生操作 | 核对 Azure、AWS、Alibaba Cloud、Caiyun、NiuTrans 的账号权限和计费。 |
| [F37 本地模型翻译](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L37) | 待验实机 | 自动测试、受控样例、原生操作 | 启动本地 Ollama 和 LM Studio 模型，完成界面翻译流程。 |
| [F38 多服务结果对照](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L38) | 待验实机与账号 | 自动测试、受控样例、原生操作 | 在固定版空白窗口复核拖动和按钮排序，加入真实 DeepL 与可信插件，和 Apple 对照并检查单次调用。 |
| [F39 快速翻译同时使用多个服务](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L39) | 待验实机与账号 | 自动测试、受控样例 | 在固定版检查服务选择、卡片、排序和多个已配置服务的并发返回，复核取消和单独重试。 |
| [F40 安装外部 Bob 插件](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L40) | 待验实机与账号 | 自动测试、受控样例 | 使用有凭据和所需权限的可信插件，核对实际调用。 |
| [F41 验证服务配置与更新插件](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L41) | 待验账号 | 自动测试、受控样例 | 核对已安装服务的在线凭据验证和更新源。 |
| [F42 查看富文本译文](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L42) | 待验实机与账号 | 自动测试、受控样例、原生操作 | 在固定版验证 VoiceOver、选择加载 HTTPS 图片以及流式输出和最终译文的一致性。 |
| [F43 查看流式翻译结果](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L43) | 待验账号 | 自动测试、受控样例 | 用真实配置的服务检查流式翻译。 |
| [F44 展开模型推理内容](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L44) | 待验实机与账号 | 自动测试、受控样例 | 在流式返回时展开和折叠推理内容，核对最终复制结果与历史记录。 |
| [F45 提示词、思考模式和输出方式](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L45) | 待验账号 | 自动测试、受控样例、原生操作 | 通过固定版核对已配置 OpenAI 模型的推理强度。 |
| [F47 固定快速翻译服务](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L47) | 待验实机与账号 | 自动测试、受控样例、原生操作 | 用实体输入打开菜单与管理页，验证固定、调用、重试和取消固定，以及外部服务的账号调用。 |

## Longshot 1.5.3

| 功能及证据 | 当前状态 | 已有证据 | 剩余步骤或原始验收内容 |
| --- | --- | --- | --- |
| [F61 区域、窗口与全屏截图](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L61) | 待验实机 | 自动测试、受控样例、原生操作 | 手动选区和选屏，验证取消、延时、光标位置、剪贴板和保存。 |
| [F62 截图旁的操作面板](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L62) | 待验实机 | 自动测试、受控样例 | 从其他应用唤起工具栏，检查复制、贴图、标注、导出和系统分享。 |
| [F63 拖动截图到其他应用](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L63) | 待验实机 | 自动测试、受控样例 | 拖入 Finder 和可接收图片的应用，验证正常放置与取消。 |
| [F65 显示器选择、选区复用与测量](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L65) | 待验实机 | 自动测试、受控样例 | 跨显示器拖动，并在捕获期间断开目标显示器。 |
| [F66 恢复区域预设与截图样式](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L66) | 待验实机 | 自动测试、受控样例 | 跨屏选取和返回，核对固定版捕获的窗口轮廓。 |
| [F67 切换选区与窗口](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L67) | 待验实机 | 自动测试、受控样例 | 在固定版用实体按键切换模式，分别捕获窗口和区域。 |
| [F71 标注与贴图](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L71) | 已验收 | 自动测试、受控样例、原生操作 | 原验收内容为跨应用检查缩放、翻转、隐藏、显示和窗口层级。 |
| [F72 操作聚焦的贴图](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L72) | 待验实机 | 自动测试、受控样例、原生操作 | 在不同缩放的实体显示器间拖动缩略图并还原。 |
| [F73 贴图按钮、文字识别与关闭快捷键](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L73) | 待验实机 | 自动测试、受控样例 | 录入并使用实体快捷键，核对固定版的外观选项。 |
| [F74 贴图移动与显示位置](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L74) | 待验实机 | 自动测试、受控样例 | 手动拖动贴图，核对跨应用层次和进入全屏空间后的显示。 |
| [F75 回看已保存的截图与标注](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L75) | 待验实机 | 自动测试、受控样例、原生操作 | 跨屏用快捷键回看，再重新打开并贴出历史截图。 |
| [F76 自定义截图和标注工具](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L76) | 已验收 | 自动测试、受控样例、原生操作 | 原验收内容为操作紧凑窗口的更多菜单，核对截图和贴图编辑器的工具顺序。 |
| [F77 从其他工作流固定剪贴板内容](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L77) | 待验实机 | 自动测试、受控样例、原生操作 | 从编辑器复制，在固定版使用贴图快捷键和右键菜单。 |
| [F78 快捷键固定当前截图](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L78) | 待验实机 | 自动测试、受控样例 | 在拖动、指向窗口及截图操作面板聚焦时使用实体快捷键。 |
| [F79 播放 GIF 贴图](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L79) | 已验收 | 自动测试、受控样例、原生操作 | 原验收内容为从 Finder 或剪贴板出发测试固定版贴图菜单。 |
| [F80 贴图右键 OCR 与复制识别结果](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L80) | 已验收 | 自动测试、受控样例、原生操作 | 原验收内容为用鼠标检查右键、按住 Control 点击、复制、围绕指针缩放和选取。 |
| [F81 直接选择贴图文字](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L81) | 已验收 | 自动测试、受控样例、原生操作 | 原验收内容为拖动选中文字，复制并粘贴到另一款应用。 |
| [F82 截图标注样式](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L82) | 待验实机 | 自动测试、受控样例 | 在固定版核对实体修饰键、角度菜单、选色与实时画笔反馈，拖动时分别用滚轮和触控板调节大小。 |
| [F83 导出尺寸、颜色与批注](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L83) | 已验收 | 自动测试、受控样例、原生操作 | 原验收内容为在截图和贴图编辑器中手动拖动测量和标注控件。 |
| [F84 滚动截图与双轴全景图](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L84) | 待验实机 | 自动测试、受控样例、原生操作 | 核对全景输出与保存框、辅助功能授权下的自动滚动、悬停、遮挡、固定边缘和换屏。 |
| [F85 滚动截图反向移动](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L85) | 待验实机 | 自动测试、受控样例、原生操作 | 在各滚动模式中手动反向滚动。 |
| [F86 调整已完成滚动截图的边缘](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L86) | 已验收 | 自动测试、受控样例、原生操作 | 原验收内容为在实际可滚动的窗口中捕获，内容改变后检查重试。 |
| [F87 设置默认滚动方向](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L87) | 已验收 | 自动测试、受控样例、原生操作 | 原验收内容为重启固定版后分别对区域和合成窗口启动滚动截屏。 |
| [F88 录屏和音频录制](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L88) | 待验实机 | 自动测试、受控样例、原生操作 | 核对实体快捷键、窗口和应用录制范围、断屏、音轨、草稿、系统分享和 macOS 14。 |
| [F89 单独录音](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L89) | 待验实机 | 自动测试、受控样例 | 核对系统音频、麦克风输入、权限、回放、保存、Finder 定位、系统分享、重启和退出。 |
| [F90 跨应用停止录制与返回草稿](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L90) | 待验实机 | 自动测试、受控样例 | 在其他应用和全屏空间上检查录制面板，核对裁剪范围和外部应用回调。 |
| [F91 像素测量与取色](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L91) | 待验实机 | 自动测试、受控样例、原生操作 | 对照 1× 与 Retina 显示器上的真实元素及粘贴后的截图。 |
| [F92 选择区域时查看像素](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L92) | 待验实机 | 自动测试、受控样例、原生操作 | 在 1× 和 Retina 显示器边缘核对已知颜色、取色器排除与复制值。 |
| [F95 屏幕文字复制进度与取消](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L95) | 待验实机 | 自动测试、受控样例 | 在固定版试用复制窗口文字和累积识别的五个快捷操作，选择屏幕或窗口并实际点击取消。 |
| [F96 朗读识别结果](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L96) | 待验实机 | 自动测试、受控样例、原生操作 | 在可播放声音时试听已识别的内容。 |
| [F97 按顺序执行截图动作](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L97) | 待验实机 | 自动测试、受控样例 | 检查剪贴板内容、贴图位置和固定版重试控件。 |
| [F98 手动保存目录与自动保存回退](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L98) | 已验收 | 自动测试、受控样例、原生操作 | 原验收内容为在固定版选择手动保存文件夹，复核同目录提示及带标注的快速保存。 |
| [F99 截图音效与通知](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L99) | 待验实机 | 自动测试、受控样例 | 试听反馈音、接收通知横幅并点击返回对应预览。 |
| [F100 跨应用截图与 OCR 回传](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L100) | 待验实机 | 自动测试、受控样例、原生取消回传 | 修复取消时焦点落回工作区的问题，验证截图与 OCR 的预览、重选、取消和成功回传。 |
| [F101 跨应用区域录制回传](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L101) | 待验实机 | 自动测试、受控样例 | 在外部录屏请求中验证选区、保存和草稿恢复。 |

## 腾讯 Lemon 5.1.13

| 功能及证据 | 当前状态 | 已有证据 | 剩余步骤或原始验收内容 |
| --- | --- | --- | --- |
| [F116 卸载应用及选定的关联数据](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L116) | 已验收 | 自动测试、受控样例、原生操作 | 原验收内容为用一次性应用复核卸载，在 Finder 中用「放回原处」恢复。 |
| [F117 查看废纸篓、设置提醒和还原项目](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L117) | 待验实机 | 自动测试、受控样例、原生操作 | 在测试用户中检查真实的废纸篓通知和点击后打开的只读页面。 |
| [F118 大文件与完全重复文件](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L118) | 待验实机 | 自动测试、受控样例、原生操作 | 从 Finder 拖入测试文件夹，检查列表和结果页的切换。 |
| [F119 照片图库相似度审阅](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L119) | 待验实机 | 自动测试、受控样例 | 在仅可访问部分照片的条件下，验证指定照片的移除与恢复。 |
| [F121 查找相似照片](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L121) | 已验收 | 自动测试、受控样例、原生操作 | 原验收内容为检查固定版多目录选择、相似照片列表和对比窗口的衔接。 |
| [F123 启动项与后台权限](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L123) | 待验实机 | 自动测试、受控样例、原生操作 | 在一次性非受管账号中比对登录项变更，在受 MDM 管理的 Mac 上检查只读处理。 |
| [F124 迁移聊天媒体](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L124) | 待验实机 | 自动测试、受控样例 | 在固定版使用单独的物理磁盘验证聊天媒体迁移，核对复制与校验中取消、重试、原件确认和恢复。 |
| [F125 按应用和类别发现聊天媒体](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L125) | 待验实机 | 自动测试、受控样例 | 将已安装聊天客户端的存储设置与发现的账号及分类比对。 |
| [F126 浏览器缓存与隐私数据清理](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L126) | 已验收 | 自动测试、受控样例、原生操作 | 原验收内容为确认浏览器已关闭，核对路径、逐项清理结果和 Finder 恢复。 |
| [F127 分类垃圾文件审阅](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L127) | 已验收 | 自动测试、受控样例、原生操作 | 原验收内容为用一次性文件在固定版执行清理，验证 Finder「放回原处」。 |
| [F130 设备、电源与网络质量](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L130) | 待验实机 | 自动测试、受控样例 | 对照受控相机或麦克风会话验证指示器，在固定版手动发起网络测试。 |
| [F131 停止与重启硬件监控](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L131) | 待验实机 | 自动测试、受控样例 | 操作固定版的监控开关，在真实相机或麦克风会话中确认启停。 |
| [F132 含子进程的应用内存统计](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L132) | 已验收 | 自动测试、受控样例、原生操作 | 原验收内容为将固定版两个内存入口的数据与「活动监视器」对照。 |
| [F133 温度、风扇与磁盘缓存](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L133) | 待验实机 | 自动测试、受控样例、原生操作 | 在测试账号验证磁盘缓存维护确认和执行结果。 |
| [F134 查找应用残留](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L134) | 待验实机 | 自动测试、受控样例、原生操作 | 检查横幅送达与实际点击后是否定位到应用残留。 |
| [F136 Xcode、Sketch、Apple Mail 与钉钉存储](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L136) | 待验实机 | 自动测试、受控样例、原生操作 | 在受控账号核查 Xcode、Sketch、Apple Mail 和 DingTalk 实际占用，并在应用存储弹出页中确认移动一次性样本。 |
| [F137 异常启动项和闲置语言](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L137) | 已验收 | 自动测试、受控样例、原生操作 | 原验收内容为与系统设置中单独为应用指定的语言对照。 |
| [F140 下载记录、已保存密码与自动填充](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L140) | 待验实机 | 自动测试、受控样例、原生操作 | 用一次性下载项目核对各浏览器仅删除记录的操作，以及访问受保护记录时的身份验证。 |
| [F143 菜单栏磁盘空间](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L143) | 已验收 | 自动测试、受控样例、原生操作 | 原验收内容为点击固定版磁盘菜单栏图标，核对详情。 |
| [F144 Xcode 生成目录](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L144) | 待验实机 | 自动测试、受控样例、原生操作 | 使用完整 Xcode 检查界面与已连接设备的符号收集。 |
| [F145 Xcode 与 Sketch 用户及容器缓存](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L145) | 待验实机 | 自动测试、受控样例、原生操作 | 以实际 Xcode 和 Sketch 缓存比对结果，验证固定版勾选流程。 |
| [F146 Sketch 本地文档历史版本](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L146) | 待验实机 | 自动测试、受控样例、原生操作 | 验证 Finder 选中当前文件，在 Sketch 内浏览已保存设计文档的历史版本。 |
| [F147 模拟器清单](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L147) | 待验实机 | 自动测试、受控样例、原生操作 | 在装有完整 Xcode 的 Mac 上核查模拟器清单。 |
| [F150 下载文件与文件夹](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L150) | 待验实机 | 自动测试、受控样例、原生操作 | 检查固定版初次访问「下载」的系统提示及拒绝后的处理。 |
| [F151 本地 iPhone、iPad 与 iPod touch 备份](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L151) | 待验实机 | 自动测试、受控样例、原生操作 | 将一次性测试设备的备份列表与 Finder 的「管理备份」对照。 |

## CodexMeter dc5f877

| 功能及证据 | 当前状态 | 已有证据 | 剩余步骤或原始验收内容 |
| --- | --- | --- | --- |
| [F165 实时读数与悬浮窗](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L165) | 已验收 | 自动测试、受控样例、原生操作 | 原验收内容为在固定版检查菜单栏各项与悬浮窗的当前读数。 |
| [F166 菜单栏指标详情与命令](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L166) | 已验收 | 自动测试、受控样例、原生操作 | 原验收内容为用实体鼠标和键盘检查菜单栏点击、导航、打开设置及工作区。 |
| [F167 刷新用量并切换详情](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L167) | 已验收 | 自动测试、受控样例、原生操作、真实账号 | 原验收内容为在实际菜单中打开「其他详情」，切换账号详情并核对实时数据。 |
| [F168 唤醒和网络恢复后刷新](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L168) | 待验实机与账号 | 自动测试、受控样例 | 让 Mac 实际睡眠和唤醒，验证网络恢复后各账号数据的刷新。 |
| [F169 趋势与详情](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L169) | 待验实机 | 自动测试、受控样例、原生操作 | 检查弹窗、休眠恢复、图表选择、键盘和 VoiceOver 导航。 |
| [F170 Codex 订阅与额度](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L170) | 已验收 | 自动测试、受控样例、原生操作、真实账号 | 原验收内容为在实体显示器上打开账号及额度菜单。 |
| [F171 TPS 面板中的近期响应速度](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L171) | 待验实机 | 自动测试、受控样例、原生操作 | 在固定版弹窗里用指针和键盘选择响应速度图表的数据点。 |
| [F172 额度重置次数](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L172) | 已验收 | 自动测试、受控样例、原生操作、真实账号 | 原验收内容为直接打开菜单，与同一账号的实时重置卡片做比较。 |
| [F173 投影悬浮窗与悬浮球右键菜单](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L173) | 待验实机 | 自动测试、受控样例、原生操作、真实账号 | 验证鼠标穿透和拖动、工作区及设置激活、换屏、切换空间、睡眠唤醒。 |
| [F174 CPU 高占用提醒](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L174) | 待验实机 | 自动测试、受控样例 | 在允许通知时检查高 CPU 通知去重、悬浮窗清除和点击跳转。 |
| [F175 额度、恢复与重置次数提醒](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L175) | 待验实机与账号 | 自动测试、受控样例、真实账号 | 用真实 Codex 账号检查通知送达、切换数据来源后的跳转及冷启动导航。 |
| [F176 独立刷新 Cursor 和 DeepSeek Harness](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L176) | 待验账号 | 自动测试、受控样例、原生操作 | 本机上次返回 Cursor 需要登录，待用已登录账号比对实时额度。 |
| [F177 终端诊断](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L177) | 待验实机与账号 | 自动测试、受控样例、原生操作、真实账号 | 在实体菜单栏点击打开面板，并在启用 Cursor 时核对真实账号用量。 |
| [F178 通用设置、诊断与版本检查](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L178) | 待验实机 | 自动测试、受控样例、原生操作 | 检查登录项批准流程、窗口外观和固定版各项双语界面。 |
| [F179 关闭工作区后保留菜单栏](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L179) | 待验实机 | 自动测试、受控样例、原生操作 | 使用菜单栏模式开关、图标和键盘命令，并在 macOS 14 上检查启动。 |
| [F180 各窗口随界面语言切换](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L180) | 已验收 | 自动测试、受控样例、原生操作 | 原验收内容为在固定版设置切换语言，核对用量、截图历史和文字识别结果。 |
| [F181 macOS 权限检查](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L181) | 待验实机 | 自动测试、受控样例、原生操作 | 用新建的 macOS 用户验证首次启动、有限照片访问、系统设置返回和系统权限文案。 |
| [F182 配置指标展示](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L182) | 待验实机与账号 | 自动测试、受控样例、原生操作 | 核对 Codex、Cursor 和 DeepSeek Harness 在菜单栏中的样式、点击与实时读数。 |
