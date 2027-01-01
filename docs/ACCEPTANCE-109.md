# Naveway 原始 109 项验收清单

[开发交接](HANDOFF.md) · [完整功能矩阵](FEATURE-MATRIX.md) · [固定版复核](ACCEPTANCE-FIXED-76.md) · [前轮 76 项记录](ACCEPTANCE-76.md) · [78 项记录](ACCEPTANCE-78.md) · [79 项记录](ACCEPTANCE-79.md) · [83 项记录](ACCEPTANCE-83.md) · [87 项记录](ACCEPTANCE-87.md)

截至 2027-01-01。第 352 轮留下的原始 109 项构成固定范围，矩阵中此前已通过的另 22 项不计入本表。已验收项沿用对应历史批次的证据。

**累计已验收 34 项，剩余 75 项。** 本轮复核了 76 项，原测试版完成 F29 的连续框选与条码追加。55 项只缺实机或环境，12 项只缺账号或服务，8 项两者都缺。列表保留历次证据类型，点击本轮结果可查验测试范围。原路径的 ad hoc 签名只匹配旧代码，原包仍为 `d5579bc`。

每个 F 编号对应交接时功能矩阵的文件行号。点击名称可查看该行的实现与证据。如果以后调整矩阵行序，请同步调整链接，核对功能名称后再更新验收结果。

| 范围 | 原始条数 | 已验收 | 仅实机 | 仅账号 | 两者均待验 | 合计待验 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Bob 1.21.3 | 31 | 7 | 6 | 12 | 6 | 24 |
| Longshot 1.5.3 | 35 | 12 | 23 | 0 | 0 | 23 |
| 腾讯 Lemon 5.1.13 | 25 | 7 | 18 | 0 | 0 | 18 |
| CodexMeter dc5f877 | 18 | 8 | 8 | 0 | 2 | 10 |
| 合计 | 109 | 34 | 55 | 12 | 8 | 75 |

## Bob 1.21.3

| 功能及证据 | 当前状态 | 已有证据 | 剩余步骤或原始验收内容 |
| --- | --- | --- | --- |
| [F15 跨应用划词翻译](FEATURE-MATRIX.md?plain=1#L15) | 待验实机 | 自动测试、受控样例。[源码修复](ACCEPTANCE-FIXED-76.md?plain=1#L68) | 用实体快捷键在编辑器、浏览器和浮窗间验证取词、点外部、Esc、焦点归还及快捷键冲突。此前 TextEdit 控制超时。 |
| [F16 核对译文并替换原选区](FEATURE-MATRIX.md?plain=1#L16) | 已验收 | 自动测试、受控样例。前轮验收通过 | 从 TextEdit 选中合成英文，打开快速翻译并核对译文，点替换后返回编辑器。保存并独立读回“蓝色的小鸟飞过森林。”，与结果一致。 |
| [F17 输入、剪贴板与截图翻译](FEATURE-MATRIX.md?plain=1#L17) | 待验实机 | 自动测试、受控样例、原生操作。[原版部分实测](ACCEPTANCE-FIXED-76.md?plain=1#L69) | 核对 Script Editor、PopClip 和 Raycast 等独立入口，以及真实外部编辑器的焦点与复制交接。 |
| [F18 快速翻译与快速 OCR 键盘操作](FEATURE-MATRIX.md?plain=1#L18) | 已验收 | 自动测试、受控样例、原生操作。前轮实机部分通过。前轮验收通过 | 固定版实测中文输入法。组词时 Esc 只撤销组词，空格选词后 Return 才翻译。另一次第一次 Return 提交 ni，第二次触发翻译。已核对语言选择与交换、收藏开关、字号复位、快速 OCR 重试与置顶、关闭。 |
| [F19 快速窗口位置与宽度](FEATURE-MATRIX.md?plain=1#L19) | 待验实机 | 自动测试、受控样例、原生操作。[原版部分实测](ACCEPTANCE-FIXED-76.md?plain=1#L70) | 真实拖动形成新宽度并重开验证，在菜单栏图标下方定位，复核 Script Editor 调用。尚不能判断拖动无变化的原因。 |
| [F20 第一语言与第二语言切换](FEATURE-MATRIX.md?plain=1#L20) | 已验收 | 自动测试、受控样例。前轮验收通过 | 固定版调换首选和备选语言后，把 TextEdit 选区“Please open the window.”静默替换为“请打开窗户。”，再恢复原设置。修复自动使用 en-CN 时的地区匹配问题，另有 6 次系统默认目标对照一致。 |
| [F21 检查与下载 Apple 翻译语言](FEATURE-MATRIX.md?plain=1#L21) | 已验收 | 自动测试、受控样例、原生操作。前轮验收通过 | 用户同意后在系统面板安装英语与简体中文。双向状态均为已安装，4 组文本分别按自动与指定方向翻译，8 次均与系统结果一致。 |
| [F22 原图翻译与分步重试](FEATURE-MATRIX.md?plain=1#L22) | 待验实机与账号 | 自动测试、受控样例、原生操作。[原版部分实测](ACCEPTANCE-FIXED-76.md?plain=1#L71) | 实屏框选后，核对已有凭据的 DeepL、其他文字服务及腾讯云 Pro、Lite 图片回包。命令行首次识别超时，复跑完成。 |
| [F23 截图翻译选择 OCR 服务](FEATURE-MATRIX.md?plain=1#L23) | 待验实机与账号 | 自动测试、受控样例、原生操作。[原版部分实测](ACCEPTANCE-FIXED-76.md?plain=1#L72) | 在原版界面明确选定已配置的外部 OCR 服务，实屏框选并确认服务端调用。本次原版界面未独立核实识别引擎。 |
| [F24 点击窗口或拖选识别范围](FEATURE-MATRIX.md?plain=1#L24) | 待验实机 | 自动测试、受控样例、原生操作。[原版部分实测](ACCEPTANCE-FIXED-76.md?plain=1#L73) | 在实体屏幕用实际快捷键分别捕获窗口和区域，确认内容、按键冲突与焦点归还。 |
| [F26 朗读原文与译文](FEATURE-MATRIX.md?plain=1#L26) | 待验实机与账号 | 自动测试、受控样例、原生操作。[专项复核](ACCEPTANCE-FIXED-76.md?plain=1#L74) | 在快速窗口、工作区和多服务卡片上实按 ⇧⌘L，试听原文与译文并核对在线语音账号。 |
| [F27 配置翻译服务与凭据](FEATURE-MATRIX.md?plain=1#L27) | 待验账号 | 自动测试、受控样例。[专项复核](ACCEPTANCE-FIXED-76.md?plain=1#L75) | 使用真实代理、授权套餐和受控失效密钥检查服务端反馈。未访问个人凭据。 |
| [F28 历史记录与收藏](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L28) | 已验收 | 自动测试、受控样例、原生操作 | 原验收内容为检查翻译历史按钮、收藏右键菜单、搜索筛选导出、阅读快捷键和保存对话框。 |
| [F29 连续识别、剪贴板 OCR 与条码](FEATURE-MATRIX.md?plain=1#L29) | 已验收 | 自动测试、受控样例、原生操作。[原版验收通过](ACCEPTANCE-FIXED-76.md?plain=1#L76) | 原签名测试版先框选三行文字，再单独框选二维码。追加内容为 NAVEWAY-QR-2026，复制后清空再粘贴，顺序、文字和分隔均一致。取消下一次选择后原内容保留。 此前超时记录保留。 |
| [F30 腾讯云旧版图片识别](FEATURE-MATRIX.md?plain=1#L30) | 待验账号 | 自动测试、受控样例。[专项复核](ACCEPTANCE-FIXED-76.md?plain=1#L77) | 需要仍有旧版 ImageTranslate 接口权限的腾讯云账号验证真实图片识别。 |
| [F31 复用腾讯云 TextTranslate 账号](FEATURE-MATRIX.md?plain=1#L31) | 待验账号 | 自动测试、受控样例、原生操作。[专项复核](ACCEPTANCE-FIXED-76.md?plain=1#L78) | 用仍有旧版 TextTranslate 权限的账号验证复用已有配置和真实返回。 |
| [F32 迁移偏好设置和已安装服务](FEATURE-MATRIX.md?plain=1#L32) | 已验收 | 自动测试、受控样例、原生操作。前轮验收通过（分段） | 沿用固定版文件选择和预览记录，补做真实钥匙串迁移。修复系统更新跟踪标志后误报文件已变更的问题。错误口令被拒，第二笔写入失败时回滚，重试恢复成功且未继承运行和联网授权。 |
| [F33 Apple Events 与 Finder 服务](FEATURE-MATRIX.md?plain=1#L33) | 待验实机 | 自动测试、受控样例、原生操作。[源码修复](ACCEPTANCE-FIXED-76.md?plain=1#L79) | 在真实编辑器和 Finder 服务验证静默替换、切焦、进度、取消及重试。沿用早前服务记录，本轮未写入编辑器。 |
| [F34 商业翻译、OCR 与语音接口](FEATURE-MATRIX.md?plain=1#L34) | 待验账号 | 自动测试、受控样例。[专项复核](ACCEPTANCE-FIXED-76.md?plain=1#L80) | 核对真实商业账号的权限、模型、语音响应和计费。 |
| [F35 托管模型翻译](FEATURE-MATRIX.md?plain=1#L35) | 待验账号 | 自动测试、受控样例。[源码修复](ACCEPTANCE-FIXED-76.md?plain=1#L81) | 需要实际部署、已授权模型、计费和在线流式结果。 |
| [F36 区域账号与公共 Index-Translate](FEATURE-MATRIX.md?plain=1#L36) | 待验账号 | 自动测试、受控样例、原生操作。[专项复核](ACCEPTANCE-FIXED-76.md?plain=1#L82) | 核对真实区域、套餐、限额，以及 Index-Translate 公共服务是否可用。 |
| [F37 本地模型翻译](FEATURE-MATRIX.md?plain=1#L37) | 待验实机 | 自动测试、受控样例、原生操作。[源码修复](ACCEPTANCE-FIXED-76.md?plain=1#L83) | 本机缺真实模型运行时。按约定跳过大文件下载，真实推理、加载、质量和取消待验。 |
| [F38 多服务结果对照](FEATURE-MATRIX.md?plain=1#L38) | 待验实机与账号 | 自动测试、受控样例、原生操作。[专项复核](ACCEPTANCE-FIXED-76.md?plain=1#L84) | 还需在原版实际拖动排序，对照已授权的 DeepL 和可信插件，核验真实计次。 |
| [F39 快速翻译同时使用多个服务](FEATURE-MATRIX.md?plain=1#L39) | 待验账号 | 自动测试、受控样例、原生操作。[源码修复](ACCEPTANCE-FIXED-76.md?plain=1#L85) | 原版多服务卡片的真实账号响应、排序、取消和单条重试仍需一起复验。 |
| [F40 安装外部 Bob 插件](FEATURE-MATRIX.md?plain=1#L40) | 待验实机与账号 | 自动测试、受控样例。[专项复核](ACCEPTANCE-FIXED-76.md?plain=1#L86) | 需要可信第三方 Bob 插件及其真实凭据，核对安装、授权和实际调用。 |
| [F41 验证服务配置与更新插件](FEATURE-MATRIX.md?plain=1#L41) | 待验账号 | 自动测试、受控样例。[源码修复](ACCEPTANCE-FIXED-76.md?plain=1#L87) | 验证真实在线服务和实际更新源。未替换原版中的插件包。 |
| [F42 查看富文本译文](FEATURE-MATRIX.md?plain=1#L42) | 待验实机与账号 | 自动测试、受控样例、原生操作。[专项复核](ACCEPTANCE-FIXED-76.md?plain=1#L88) | 用 VoiceOver 试听，核对允许的 HTTPS 图片开关、在线模型的流式与最终文档。 |
| [F43 查看流式翻译结果](FEATURE-MATRIX.md?plain=1#L43) | 待验账号 | 自动测试、受控样例。[源码修复](ACCEPTANCE-FIXED-76.md?plain=1#L89) | 实际在线服务的流式连接、取消与最终译文待验。 |
| [F44 展开模型推理内容](FEATURE-MATRIX.md?plain=1#L44) | 待验账号 | 自动测试、受控样例。[源码修复](ACCEPTANCE-FIXED-76.md?plain=1#L90) | 用实际推理模型核对流式显示、折叠状态和历史保存。 |
| [F45 提示词、思考模式和输出方式](FEATURE-MATRIX.md?plain=1#L45) | 待验账号 | 自动测试、受控样例、原生操作。[源码修复](ACCEPTANCE-FIXED-76.md?plain=1#L91) | 需要已授权的 OpenAI 模型核对提示词、推理强度与输出限制。 |
| [F47 固定快速翻译服务](FEATURE-MATRIX.md?plain=1#L47) | 待验账号 | 自动测试、受控样例、原生操作。[专项复核](ACCEPTANCE-FIXED-76.md?plain=1#L92) | 只剩外部服务的真实账号调用及失败后重试。 |

## Longshot 1.5.3

| 功能及证据 | 当前状态 | 已有证据 | 剩余步骤或原始验收内容 |
| --- | --- | --- | --- |
| [F61 区域、窗口与全屏截图](FEATURE-MATRIX.md?plain=1#L61) | 待验实机 | 自动测试、受控样例、原生操作。[源码修复](ACCEPTANCE-FIXED-76.md?plain=1#L100) | 实际选择区域、窗口和整屏，复核延时、取消、包含光标、复制及保存的组合。 |
| [F62 截图旁的操作面板](FEATURE-MATRIX.md?plain=1#L62) | 待验实机 | 自动测试、受控样例、原生操作。[源码修复](ACCEPTANCE-FIXED-76.md?plain=1#L101) | 从外部应用调出面板，连续完成复制、贴图、标注、导出与真实接收端分享。 |
| [F63 拖动截图到其他应用](FEATURE-MATRIX.md?plain=1#L63) | 待验实机 | 自动测试、受控样例。[源码修复](ACCEPTANCE-FIXED-76.md?plain=1#L102) | 实际拖入 Finder 及图片应用并中途取消，验证各接收端。测试期间有系统沙盒扩展警告。 |
| [F65 显示器选择、选区复用与测量](FEATURE-MATRIX.md?plain=1#L65) | 待验实机 | 自动测试、受控样例、双屏诊断、原生操作。[原版部分实测](ACCEPTANCE-FIXED-76.md?plain=1#L103) | 在多块实体显示器间拖选、断开目标屏并检查坐标和预设恢复。 |
| [F66 恢复区域预设与截图样式](FEATURE-MATRIX.md?plain=1#L66) | 待验实机 | 自动测试、受控样例、双屏诊断、原生操作。[原版部分实测](ACCEPTANCE-FIXED-76.md?plain=1#L104) | 实机切换显示器再返回，查看窗口阴影、轮廓、保存样式与选区恢复。 |
| [F67 切换选区与窗口](FEATURE-MATRIX.md?plain=1#L67) | 待验实机 | 自动测试、受控样例、原生操作。[原版部分实测](ACCEPTANCE-FIXED-76.md?plain=1#L105) | 用实体按键双向切换并分别完成窗口和区域捕获，特别是从区域切回窗口后的落点。 |
| [F71 标注与贴图](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L71) | 已验收 | 自动测试、受控样例、原生操作 | 原验收内容为跨应用检查缩放、翻转、隐藏、显示和窗口层级。 |
| [F72 操作聚焦的贴图](FEATURE-MATRIX.md?plain=1#L72) | 待验实机 | 自动测试、受控样例、原生操作。[专项复核](ACCEPTANCE-FIXED-76.md?plain=1#L106) | 在不同缩放比例的实体屏幕间拖移，核对焦点、还原位置和尺寸。 |
| [F73 贴图按钮、文字识别与关闭快捷键](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L73) | 已验收 | 自动测试、受控样例、原生操作 | 原验收内容为录入并使用实体快捷键，核对固定版的外观选项。 |
| [F74 贴图移动与显示位置](FEATURE-MATRIX.md?plain=1#L74) | 待验实机 | 自动测试、受控样例。[专项复核](ACCEPTANCE-FIXED-76.md?plain=1#L107) | 拖动真实贴图、切到其他应用并进入全屏空间，检查层级与位置。 |
| [F75 回看已保存的截图与标注](FEATURE-MATRIX.md?plain=1#L75) | 已验收 | 自动测试、受控样例、原生操作。[验收通过](ACCEPTANCE-78.md?plain=1#L124) | 在原版三张合成历史之间用逗号和句点回看，移到另一块显示器后再次往返。重新打开二维码图贴出，另实测标注、撤销重做和复制。源码修复快速切图期间误用旧图。 |
| [F76 自定义截图和标注工具](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L76) | 已验收 | 自动测试、受控样例、原生操作 | 原验收内容为操作紧凑窗口的更多菜单，核对截图和贴图编辑器的工具顺序。 |
| [F77 从其他工作流固定剪贴板内容](FEATURE-MATRIX.md?plain=1#L77) | 待验实机 | 自动测试、受控样例、原生操作。[专项复核](ACCEPTANCE-FIXED-76.md?plain=1#L108) | 从真实编辑器复制后调用全局贴图快捷键与右键入口，核对原应用的焦点。 |
| [F78 快捷键固定当前截图](FEATURE-MATRIX.md?plain=1#L78) | 待验实机 | 自动测试、受控样例。[专项复核](ACCEPTANCE-FIXED-76.md?plain=1#L109) | 在拖选过程中、窗口指向时及操作面板聚焦时实按快捷键，核对固定内容。 |
| [F79 播放 GIF 贴图](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L79) | 已验收 | 自动测试、受控样例、原生操作 | 原验收内容为从 Finder 或剪贴板出发测试固定版贴图菜单。 |
| [F80 贴图右键 OCR 与复制识别结果](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L80) | 已验收 | 自动测试、受控样例、原生操作 | 原验收内容为用鼠标检查右键、按住 Control 点击、复制、围绕指针缩放和选取。 |
| [F81 直接选择贴图文字](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L81) | 已验收 | 自动测试、受控样例、原生操作 | 原验收内容为拖动选中文字，复制并粘贴到另一款应用。 |
| [F82 截图标注样式](FEATURE-MATRIX.md?plain=1#L82) | 待验实机 | 自动测试、受控样例。[专项复核](ACCEPTANCE-FIXED-76.md?plain=1#L110) | 在原版实按修饰键、操作角度和选色面板，分别用滚轮及触控板在落笔期间调整。 |
| [F83 导出尺寸、颜色与批注](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L83) | 已验收 | 自动测试、受控样例、原生操作 | 原验收内容为在截图和贴图编辑器中手动拖动测量和标注控件。 |
| [F84 滚动截图与双轴全景图](FEATURE-MATRIX.md?plain=1#L84) | 待验实机 | 自动测试、受控样例、原生操作、双屏诊断。[源码修复](ACCEPTANCE-FIXED-76.md?plain=1#L111) | 真实区域与全景的自动滚动、悬停、遮挡恢复、跨屏及保存面板组合待验。稀疏样本仍可能被保守拒绝。 |
| [F85 滚动截图反向移动](FEATURE-MATRIX.md?plain=1#L85) | 待验实机 | 自动测试、受控样例、原生操作、双屏诊断。[源码修复](ACCEPTANCE-FIXED-76.md?plain=1#L112) | 用实际鼠标或触控板在选区、逐帧和全景模式连续反向滚动。 |
| [F86 调整已完成滚动截图的边缘](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L86) | 已验收 | 自动测试、受控样例、原生操作 | 原验收内容为在实际可滚动的窗口中捕获，内容改变后检查重试。 |
| [F87 设置默认滚动方向](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L87) | 已验收 | 自动测试、受控样例、原生操作 | 原验收内容为重启固定版后分别对区域和合成窗口启动滚动截屏。 |
| [F88 录屏和音频录制](FEATURE-MATRIX.md?plain=1#L88) | 待验实机 | 自动测试、受控样例、原生操作、20 轮录制样本。[源码修复](ACCEPTANCE-FIXED-76.md?plain=1#L113) | 用真实窗口和应用录制，检查全屏空间、断屏、实际音轨、快捷键与系统分享，另需 macOS 14。 |
| [F89 单独录音](FEATURE-MATRIX.md?plain=1#L89) | 待验实机 | 自动测试、受控样例、20 轮录制样本。[源码修复](ACCEPTANCE-FIXED-76.md?plain=1#L114) | 真实系统音频、麦克风、授权边界、试听、Finder 定位和系统分享待验。 |
| [F90 跨应用停止录制与返回草稿](FEATURE-MATRIX.md?plain=1#L90) | 待验实机 | 自动测试、受控样例、20 轮录制样本。[源码修复](ACCEPTANCE-FIXED-76.md?plain=1#L115) | 从其他应用及全屏空间控制录制，核对真实裁剪范围、停止后回到草稿与外部回调。 |
| [F91 像素测量与取色](FEATURE-MATRIX.md?plain=1#L91) | 待验实机 | 自动测试、受控样例、原生操作、双屏诊断。[原版部分实测](ACCEPTANCE-FIXED-76.md?plain=1#L116) | 实体 1× 和 Retina 两种屏幕上对照真实元素，检查键盘量距、取色和粘贴。 |
| [F92 选择区域时查看像素](FEATURE-MATRIX.md?plain=1#L92) | 待验实机 | 自动测试、受控样例、原生操作、双屏诊断。[原版部分实测](ACCEPTANCE-FIXED-76.md?plain=1#L117) | 实体双倍率屏幕边缘对照颜色，确认排除取色器和 Naveway 自身窗口。 |
| [F95 屏幕文字复制进度与取消](FEATURE-MATRIX.md?plain=1#L95) | 待验实机 | 自动测试、受控样例、原生操作。[源码修复](ACCEPTANCE-FIXED-76.md?plain=1#L118) | 在原版使用五个快捷操作，实选屏幕及窗口，确认进度面板并实际点击取消。 |
| [F96 朗读识别结果](FEATURE-MATRIX.md?plain=1#L96) | 待验实机 | 自动测试、受控样例、原生操作。[专项复核](ACCEPTANCE-FIXED-76.md?plain=1#L119) | 试听实际识别内容、停止和后续朗读，并核对没有读出条码。 |
| [F97 按顺序执行截图动作](FEATURE-MATRIX.md?plain=1#L97) | 已验收 | 自动测试、受控样例。[验收通过](ACCEPTANCE-78.md?plain=1#L137) | 在原版实际运行复制 PNG、贴图和保存。前两步成功，保存因没有目录失败。点「选择文件夹并保存」后仅补存一次。前后贴图均为一张，剪贴板只变更一次，唯一文件与 2,415 字节二维码完全一致。 |
| [F98 手动保存目录与自动保存回退](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L98) | 已验收 | 自动测试、受控样例、原生操作 | 原验收内容为在固定版选择手动保存文件夹，复核同目录提示及带标注的快速保存。 |
| [F99 截图音效与通知](FEATURE-MATRIX.md?plain=1#L99) | 待验实机 | 自动测试、受控样例、原生操作。[原版部分实测](ACCEPTANCE-FIXED-76.md?plain=1#L120) | 实际播放提示音、接收系统横幅，点按后核对打开的截图。 |
| [F100 跨应用截图与 OCR 回传](FEATURE-MATRIX.md?plain=1#L100) | 待验实机 | 自动测试、原生取消回传、单屏焦点复测、合成图重选回传、异常取消回归、原生操作。[原版部分实测](ACCEPTANCE-FIXED-76.md?plain=1#L121) | 用真实接收应用在两块屏幕上发起请求，验证切焦、预览、重选、取消及回传。 |
| [F101 跨应用区域录制回传](FEATURE-MATRIX.md?plain=1#L101) | 待验实机 | 自动测试、受控样例、20 轮录制样本。[源码修复](ACCEPTANCE-FIXED-76.md?plain=1#L122) | 从真实外部应用请求区域录制，逐步检查保存、回调及失败时回到草稿。 |

## 腾讯 Lemon 5.1.13

| 功能及证据 | 当前状态 | 已有证据 | 剩余步骤或原始验收内容 |
| --- | --- | --- | --- |
| [F116 卸载应用及选定的关联数据](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L116) | 已验收 | 自动测试、受控样例、原生操作 | 原验收内容为用一次性应用复核卸载，在 Finder 中用「放回原处」恢复。 |
| [F117 查看废纸篓、设置提醒和还原项目](FEATURE-MATRIX.md?plain=1#L117) | 待验实机 | 自动测试、受控样例、原生操作。[专项复核](ACCEPTANCE-FIXED-76.md?plain=1#L130) | 需一次性系统用户，在真实废纸篓检查提醒、通知点击、只读列表和还原。 |
| [F118 大文件与完全重复文件](FEATURE-MATRIX.md?plain=1#L118) | 待验实机 | 自动测试、受控样例、原生操作。[源码修复](ACCEPTANCE-FIXED-76.md?plain=1#L131) | 仍需从 Finder 实际拖入文件夹，核对结果页切换与取消。 |
| [F119 照片图库相似度审阅](FEATURE-MATRIX.md?plain=1#L119) | 待验实机 | 自动测试、受控样例。[专项复核](ACCEPTANCE-FIXED-76.md?plain=1#L132) | 在可丢弃的照片图库核对有限访问、原图、最近删除和恢复。 |
| [F121 查找相似照片](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L121) | 已验收 | 自动测试、受控样例、原生操作 | 原验收内容为检查固定版多目录选择、相似照片列表和对比窗口的衔接。 |
| [F123 启动项与后台权限](FEATURE-MATRIX.md?plain=1#L123) | 待验实机 | 自动测试、受控样例、原生操作。[专项复核](ACCEPTANCE-FIXED-76.md?plain=1#L133) | 用普通测试用户和真正受 MDM 管理的设备，分别复核可修改与只读限制。 |
| [F124 迁移聊天媒体](FEATURE-MATRIX.md?plain=1#L124) | 待验实机 | 自动测试、受控样例。[专项复核](ACCEPTANCE-FIXED-76.md?plain=1#L134) | 独立外置磁盘与带修复的界面仍缺，需实际核对取消、重试、移除原件和恢复。 |
| [F125 按应用和类别发现聊天媒体](FEATURE-MATRIX.md?plain=1#L125) | 待验实机 | 自动测试、受控样例、本机目录预检。[专项复核](ACCEPTANCE-FIXED-76.md?plain=1#L135) | 对照实际客户端存储设置和目录布局。没有进入个人账号或读取对话。 |
| [F126 浏览器缓存与隐私数据清理](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L126) | 已验收 | 自动测试、受控样例、原生操作 | 原验收内容为确认浏览器已关闭，核对路径、逐项清理结果和 Finder 恢复。 |
| [F127 分类垃圾文件审阅](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L127) | 已验收 | 自动测试、受控样例、原生操作 | 原验收内容为用一次性文件在固定版执行清理，验证 Finder「放回原处」。 |
| [F130 设备、电源与网络质量](FEATURE-MATRIX.md?plain=1#L130) | 待验实机 | 自动测试、受控样例、原生操作。[专项复核](ACCEPTANCE-FIXED-76.md?plain=1#L136) | 需受控输入占用并对照系统指示器，以及原版手动网络质量测量。未打开音视频输入或跑测速。 |
| [F131 停止与重启硬件监控](FEATURE-MATRIX.md?plain=1#L131) | 待验实机 | 自动测试、受控样例、原生操作。[专项复核](ACCEPTANCE-FIXED-76.md?plain=1#L137) | 在包含源码修复的原路径界面上，对照正在使用的麦克风或摄像头，验证开关及提醒。 |
| [F132 含子进程的应用内存统计](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L132) | 已验收 | 自动测试、受控样例、原生操作 | 原验收内容为将固定版两个内存入口的数据与「活动监视器」对照。 |
| [F133 温度、风扇与磁盘缓存](FEATURE-MATRIX.md?plain=1#L133) | 待验实机 | 自动测试、受控样例、原生操作。[专项复核](ACCEPTANCE-FIXED-76.md?plain=1#L138) | 在一次性用户核对维护确认界面和真实清理结果。 |
| [F134 查找应用残留](FEATURE-MATRIX.md?plain=1#L134) | 待验实机 | 自动测试、受控样例、原生操作。[专项复核](ACCEPTANCE-FIXED-76.md?plain=1#L139) | 需系统实际送达残留通知，点击后核对目标与重新安装后的保护。 |
| [F136 Xcode、Sketch、Apple Mail 与钉钉存储](FEATURE-MATRIX.md?plain=1#L136) | 待验实机 | 自动测试、受控样例、原生操作。[专项复核](ACCEPTANCE-FIXED-76.md?plain=1#L140) | 对照真实应用产生的占用，在可还原的测试资料上完成移除及恢复。 |
| [F137 异常启动项和闲置语言](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L137) | 已验收 | 自动测试、受控样例、原生操作 | 原验收内容为与系统设置中单独为应用指定的语言对照。 |
| [F140 下载记录、已保存密码与自动填充](FEATURE-MATRIX.md?plain=1#L140) | 待验实机 | 自动测试、受控样例、原生操作。[专项复核](ACCEPTANCE-FIXED-76.md?plain=1#L141) | 一次性真实浏览器资料和系统身份认证待验。没有查看个人下载记录、密码或自动填充内容。 |
| [F143 菜单栏磁盘空间](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L143) | 已验收 | 自动测试、受控样例、原生操作 | 原验收内容为点击固定版磁盘菜单栏图标，核对详情。 |
| [F144 Xcode 生成目录](FEATURE-MATRIX.md?plain=1#L144) | 待验实机 | 自动测试、受控样例、原生操作。[专项复核](ACCEPTANCE-FIXED-76.md?plain=1#L142) | 需要完整 Xcode 和连接设备产生的实际符号与构建目录，对照系统占用。 |
| [F145 Xcode 与 Sketch 用户及容器缓存](FEATURE-MATRIX.md?plain=1#L145) | 待验实机 | 自动测试、受控样例、原生操作。[专项复核](ACCEPTANCE-FIXED-76.md?plain=1#L143) | 在真正安装的 Xcode 与 Sketch 中核对勾选范围和真实容量。 |
| [F146 Sketch 本地文档历史版本](FEATURE-MATRIX.md?plain=1#L146) | 待验实机 | 自动测试、受控样例、原生操作。[专项复核](ACCEPTANCE-FIXED-76.md?plain=1#L144) | 还需在 Sketch 内检查真实文档历史和恢复结果。 |
| [F147 模拟器清单](FEATURE-MATRIX.md?plain=1#L147) | 待验实机 | 自动测试、受控样例、原生操作。[专项复核](ACCEPTANCE-FIXED-76.md?plain=1#L145) | 完整 Xcode、真实模拟器与系统清单对照待验。 |
| [F150 下载文件与文件夹](FEATURE-MATRIX.md?plain=1#L150) | 待验实机 | 自动测试、受控样例、原生操作。[专项复核](ACCEPTANCE-FIXED-76.md?plain=1#L146) | 使用独立用户验证真实下载目录首次授权、拒绝与恢复。 |
| [F151 本地 iPhone、iPad 与 iPod touch 备份](FEATURE-MATRIX.md?plain=1#L151) | 待验实机 | 自动测试、受控样例、原生操作。[专项复核](ACCEPTANCE-FIXED-76.md?plain=1#L147) | 需一次性设备备份和 Finder 管理备份清单实测。头部合格不能证明整份备份可恢复。原测试版仍缺前轮备份修复。 |

## CodexMeter dc5f877

| 功能及证据 | 当前状态 | 已有证据 | 剩余步骤或原始验收内容 |
| --- | --- | --- | --- |
| [F165 实时读数与悬浮窗](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L165) | 已验收 | 自动测试、受控样例、原生操作 | 原验收内容为在固定版检查菜单栏各项与悬浮窗的当前读数。 |
| [F166 菜单栏指标详情与命令](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L166) | 已验收 | 自动测试、受控样例、原生操作 | 原验收内容为用实体鼠标和键盘检查菜单栏点击、导航、打开设置及工作区。 |
| [F167 刷新用量并切换详情](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L167) | 已验收 | 自动测试、受控样例、原生操作、真实账号 | 原验收内容为在实际菜单中打开「其他详情」，切换账号详情并核对实时数据。 |
| [F168 唤醒和网络恢复后刷新](FEATURE-MATRIX.md?plain=1#L168) | 待验实机与账号 | 自动测试、受控样例。[专项复核](ACCEPTANCE-FIXED-76.md?plain=1#L155) | 真实睡眠、唤醒、网络恢复和在线账号数据联测待验，未改系统电源或网络。 |
| [F169 趋势与详情](FEATURE-MATRIX.md?plain=1#L169) | 待验实机 | 自动测试、受控样例、原生操作。[专项复核](ACCEPTANCE-FIXED-76.md?plain=1#L156) | 仍需实机唤醒后的键盘、VoiceOver 与长期开窗体验。前次左方向键控制超时，离屏测试未代替实按。 |
| [F170 Codex 订阅与额度](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L170) | 已验收 | 自动测试、受控样例、原生操作、真实账号 | 原验收内容为在实体显示器上打开账号及额度菜单。 |
| [F171 TPS 面板中的近期响应速度](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L171) | 已验收 | 自动测试、受控样例、原生操作 | 原验收内容为在固定版弹窗里用指针和键盘选择响应速度图表的数据点。 |
| [F172 额度重置次数](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L172) | 已验收 | 自动测试、受控样例、原生操作、真实账号 | 原验收内容为直接打开菜单，与同一账号的实时重置卡片做比较。 |
| [F173 投影悬浮窗与悬浮球右键菜单](FEATURE-MATRIX.md?plain=1#L173) | 待验实机 | 自动测试、受控样例、原生操作、真实账号。[源码修复](ACCEPTANCE-FIXED-76.md?plain=1#L157) | 实体桌面上核对点击穿透、拖动、右键菜单、全屏空间和睡眠恢复。 |
| [F174 CPU 高占用提醒](FEATURE-MATRIX.md?plain=1#L174) | 待验实机 | 自动测试、受控样例。[专项复核](ACCEPTANCE-FIXED-76.md?plain=1#L158) | 真实 CPU 越线通知送达、去重、悬浮提示清除和点击跳转仍待验。 |
| [F175 额度、恢复与重置次数提醒](FEATURE-MATRIX.md?plain=1#L175) | 待验实机与账号 | 自动测试、受控样例、真实账号。[源码修复](ACCEPTANCE-FIXED-76.md?plain=1#L159) | 真实账号、系统通知、重启后点击、切换来源及恢复额度提醒仍待联测。 |
| [F176 独立刷新 Cursor 和 DeepSeek Harness](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L176) | 已验收 | 自动测试、受控样例、原生操作、真实账号 | 原验收内容为使用已登录 Cursor 核对实时额度，并独立刷新 DeepSeek Harness。 |
| [F177 终端诊断](FEATURE-MATRIX.md?plain=1#L177) | 待验实机 | 自动测试、受控样例、原生操作、真实账号。[专项复核](ACCEPTANCE-FIXED-76.md?plain=1#L160) | 在真实菜单栏核对已启用来源、弹窗和登录后的 Cursor 等账号数据。 |
| [F178 通用设置、诊断与版本检查](FEATURE-MATRIX.md?plain=1#L178) | 待验实机 | 自动测试、受控样例、原生操作。[源码修复](ACCEPTANCE-FIXED-76.md?plain=1#L161) | 需要可连续验证的签名、真实登录项批准及未覆盖的双语外观组合。原测试版保持原样。 |
| [F179 关闭工作区后保留菜单栏](FEATURE-MATRIX.md?plain=1#L179) | 待验实机 | 自动测试、受控样例、原生操作。[专项复核](ACCEPTANCE-FIXED-76.md?plain=1#L162) | 在实际菜单栏反复关闭与重开工作区，检查图标和键盘命令，并在 macOS 14 验证启动。 |
| [F180 各窗口随界面语言切换](https://github.com/spider-man-peter-park/naveway/blob/main/docs/FEATURE-MATRIX.md?plain=1#L180) | 已验收 | 自动测试、受控样例、原生操作 | 原验收内容为在固定版设置切换语言，核对用量、截图历史和文字识别结果。 |
| [F181 macOS 权限检查](FEATURE-MATRIX.md?plain=1#L181) | 待验实机 | 自动测试、受控样例、原生操作。[源码修复](ACCEPTANCE-FIXED-76.md?plain=1#L163) | 新用户首次运行、真实有限照片范围与从系统设置返回后的权限更新需专门环境。 |
| [F182 配置指标展示](FEATURE-MATRIX.md?plain=1#L182) | 待验实机 | 自动测试、受控样例、原生操作、真实账号。[专项复核](ACCEPTANCE-FIXED-76.md?plain=1#L164) | 仍需点击真实菜单栏来源，核对登录后 Codex、Cursor、DeepSeek Harness 的实时样式与读数。 |
