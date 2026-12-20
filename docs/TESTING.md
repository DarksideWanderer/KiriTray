# 验证清单

在项目根目录运行。测试使用临时文件和独立样本。下列构建检查不会启动应用或启用 Finder 扩展。

```sh
swift test
Scripts/build-app.sh --preview
codesign --verify --deep --strict --verbose .build/preview/KiriTray.app
```

没有安装 7-Zip 时，依赖它的测试会跳过。需要完整归档覆盖时先确认 `7zz` 或 `7z` 可用，再运行 `swift test --filter SevenZipTests`。macOS 的权限、硬件状态和第三方应用会影响实机结果，不能用单测数量推算可用率。

## 制作发布用 DMG

在 Apple Silicon Mac 上从干净的源码构建。主应用和 Finder 扩展的 `CFBundleShortVersionString` 必须与版本号的数字部分一致，主应用、扩展和 XPC 服务的 `CFBundleVersion` 必须一致。先运行 `swift test`。以下命令只生成本地文件，不发布到 GitHub，不注册 Finder 扩展。

```sh
Scripts/package-release.sh --ad-hoc 0.2.0-beta.1
zsh Scripts/UITests/check-workers.sh --distribution
```

临时签名包的文件名带有 `unnotarized`，仅作为预发布版本。脚本在 `dist/releases` 下生成只读 DMG 和同名的 `.sha256` 文件。它校验架构、版本、签名和挂载后的应用内容。校验值只能用于比对文件，无法证明发布者身份。

正式分发需要先在本机钥匙串安装带私钥的 [Developer ID Application 证书](https://developer.apple.com/help/account/certificates/create-developer-id-certificates/)。用 `security find-identity -v -p codesigning` 查找该证书的 SHA-1 指纹。首次使用 `xcrun notarytool store-credentials KiriTray`，在本地交互输入 Apple 账号、团队 ID 和 App 专用密码。凭据只保存在钥匙串中。

```sh
export KIRITRAY_SIGNING_IDENTITY='<Developer ID Application 证书的 SHA-1 指纹>'
export KIRITRAY_NOTARY_PROFILE=KiriTray
Scripts/package-release.sh --notarize 0.2.0
```

正式流程从内到外启用 Hardened Runtime、签名并添加可信时间戳，然后签署 DMG，提交 [Apple 公证](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution/)。只有返回 `Accepted`、附加公证票据并通过验证后才会输出文件。若被拒绝，使用 `xcrun notarytool log <提交编号> --keychain-profile KiriTray` 检查原因。请在另一台 Mac 上通过浏览器下载并验证首次启动及 Finder 操作，再标为正式版。

## 项目首页预览

在项目根目录先完成 `Scripts/build-app.sh --preview` 生成图标，再运行以下命令。脚本使用预设的剪贴板和监测数据，离屏渲染菜单和面板。发布前检查两张 `preview.png` 的文字、原生控件和数据，再分别复制到 `docs/preview-zh.png` 与 `docs/preview-en.png`。

```sh
swift build
mkdir -p .build/screens/zh .build/screens/en
xcrun swiftc -parse-as-library -I .build/debug/Modules -I Sources/CArchive \
  Scripts/UITests/DashboardPreview.swift -Xlinker -filelist \
  -Xlinker .build/debug/KiriTray.product/Objects.LinkFileList -o .build/screens/dashboard
.build/screens/dashboard .build/screens/zh --cover -TAIO.interfaceLanguage zh-Hans
.build/screens/dashboard .build/screens/en --cover -TAIO.interfaceLanguage en
```

## 服务隔离检查

先运行 `swift build`，再运行 `zsh Scripts/UITests/check-workers.sh`。脚本使用当前调试产物创建一次性宿主。只对这个宿主包内且已核验路径的测试进程发送挂起和终止信号。测试覆盖独立进程编号、超时、已完成索引在服务崩溃后继续使用、按需恢复、手动停止、重启、采样、只读音频枚举和生成图片的文字识别。系统可能推迟服务重启约 10 秒。

在打包版打开「设置 → 模块管理」，检查暂停后后台事件不会拉起该服务。重启后主动发起新任务。切换页面、刷新结果、关闭窗口后核对旧响应不会覆盖新选择。测试音频时区分设备枚举和混音开关。只在用户许可下操作实际播放设备。未打包的 `swift run` 和普通单测使用进程内执行路径，不能证明进程隔离。

## 多语言检查

运行 `swift test --filter LocalizationTests` 核对五种语言的键、占位符、权限用途、Finder 菜单及旧配置兼容性。主应用资源位于 `Sources/TAIO/Localization`，权限提示在 `Resources`，Finder 扩展独立加载 `Extensions/TAIOFinderSync` 下的资源。共用菜单的翻译需要保持一致。格式参数使用带序号的字符串占位符，如 `%1$@` 和 `%2$@`，可按语序调整位置。

实机检查时逐一选择语言，退出并重开 KiriTray，检查最小窗口、菜单栏面板、录屏选区、长截图工具栏和 Finder 原生菜单。确认自定义路径、菜单栏排列和快捷键不变。最后恢复「跟随系统」。系统授权对话框的语言由 macOS 决定。

## 交互回归

真实桌面测试前先保存工作，退出其他 KiriTray 实例，检查同类软件和 Finder 扩展是否干扰。可运行只读检查 `Scripts/UITests/check-isolation.sh all`。仅在隔离环境手动运行 [交互样本](../Scripts/UITests)，其中部分会移动指针、发送按键、打开测试窗口或请求系统权限。

| 模块 | 最小检查 |
| --- | --- |
| Finder | 本地、iCloud、网络和外接卷分别测试空白处、选中项目、同名新建和只读目录。确认 ⇧ 加右键不会重复弹出菜单。 |
| 窗口与菜单栏 | 同应用两个窗口分别选择，检查右键避让、反向切换、Esc 取消、手动打乱顺序后按缓存恢复。 |
| 捕获 | 菜单打开时触发截图，检查定格、复制、保存和取消。录屏检查倒计时取消、定时停止和音画同步。 |
| 长截图 | 框选测试文章，确认解冻后静止，点「自动滚动」才开始。覆盖固定栏、变速、无滚动和页尾。若外接屏使用 BetterDisplay 全屏滤镜，保持滤镜开启复测。用其他窗口遮住选区中心，确认暂停且不向遮挡窗口发送滚轮事件。恢复原窗口后，首帧失败可点「重试」，中途失败可点「继续」并保留已拼接的内容。 |
| 剪贴板与快捷键 | 检查排除应用、快速复制、历史重载、菜单读取超时和切换前台应用后取消旧操作。 |
| 扫描与回收 | 使用临时目录和测试副本，测试同名、硬链接、共享目录、扫描后替换文件及取消。确认未选项目保持不变。 |
| 垃圾筛选 | 默认不限时间。核对三种状态的容量合计、按应用展开、跨页搜索与取消。应用容器、下载目录安装包及废纸篓按需开启。系统目录、废纸篓、受保护项目不可选。只用临时样本测试回收。默认处理当前范围内的推荐项，勾选后只处理当前范围各页的勾选项，全部取消后操作不可用。核对跨分类隔离、搜索范围、恢复推荐、清理后保留当前页、末页回退和跳过的文件。 |
| 归档 | 校验解压内容，覆盖中文名、错密、损坏内容、缺卷、目标重名和取消。失败后检查无新输出和残留临时目录。 |
| 音量 | 区分音量为零和设备静音。用隔离样本检查自动接入、应用退出后保留、重启恢复、总开关和设备清理。 |

## 长截图停止时的诊断

用 `swift test --filter LongCaptureMotionTests` 在本地渲染的数学文章上复测动态侧栏、内嵌视频、相距较远的两块动画和窄列滚动。正文停下后，即使播放器仍在换帧，截图高度和已拼接的内容也应保持不变。再次滚动时检查视频上下的文字有无重复或缺行。

实机框选时，尽量在视频附近保留会随页面滚动的正文。只有视频画面时，镜头上下移动和页面滚动可能无法区分。

如果出现「未能确认页面位移」，记下时间，并在本机查看最近十分钟的匹配记录。

```sh
/usr/bin/log show --last 10m --info --style compact --predicate 'subsystem == "com.darkside.TAIO" AND category == "long-capture"'
```

`Mismatch` 记录拒绝原因、已接受帧数、滚轮步长、本次滚轮已拼接的像素数、变化行跨度和候选位移。位移为 0 时可能没有可信候选。`Settled` 表示同一次滚动中的微小回退已被识别，未重复拼接。诊断不写入截图、窗口标题或正文。

## 独立混音样本

需要可用的纯输出立体声设备和系统音频录制权限。仅连接测试程序创建的两个无声子进程。运行前退出正在自动接入应用的 KiriTray 实例，避免重复处理样本。

```sh
mkdir -p .build/checks
xcrun swiftc -O -parse-as-library Scripts/UITests/SoundMixCheck.swift \
  Sources/TAIO/AudioHardware.swift Sources/TAIO/SoundStore.swift \
  Sources/TAIO/SoundCatalog.swift Sources/TAIO/BackgroundWork.swift \
  Sources/TAIO/AppMixer.swift Sources/TAIO/AppIdentity.swift Sources/TAIO/Localization.swift -o .build/checks/SoundMixCheck
.build/checks/SoundMixCheck
.build/checks/SoundMixCheck --short-cues
```

`--short-cues` 让两个空闲辅助进程共用一个应用音量。先设为 0%，再依次播放 75 毫秒的无声数据。检查每个静音 tap 是否在播放前就挂接到私有聚合设备，核对 UUID、活动子 tap 和播放间隔内的挂接状态。静音设备应无物理子设备、无输出流，且不启动 I/O。解除静音、再次静音和关闭混音后检查清理状态。

仅回读 tap 的 `.muted` 属性无法证明系统已执行静音。实机复测时，在“控制台”中筛选 `coreaudiod` 和测试名 `KiriTray · Editor`，核对两条 `AddMuter` 记录均出现在短音开始前，直到主动解除静音时才出现 `RemoveMuter`。无声样本无法测量扬声器的实际声压。

## 提交前

采用 Conventional Commits。标题使用 `type(scope): summary`，例如 `fix(finder): move transfers off the main actor`。类型按改动选择 `feat`、`fix`、`refactor`、`test`、`docs` 或 `build`。每次提交聚焦一个可独立验证的改动，相关测试和翻译一起提交。需要解释行为变化时在正文写明影响与原因。

检查 `git status --short` 和 `git diff --cached --check`。构建产物、个人截图、研究材料、证书和本机配置留在仓库之外。新增测试图片应来自可复现的自有样本，逐项确认画面与元数据后再加入白名单。
