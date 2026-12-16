# KiriTray 工程大纲

项目面向 macOS 15 及以上版本。优先保证全局输入不受干扰、操作可以停止、原始文件与用户设置得到保留。常驻逻辑尽量由系统事件触发，预览、分析和编码按需运行。

## 代码入口

| 模块 | 主要入口 | 维护重点 |
| --- | --- | --- |
| 应用与菜单栏 | [页面索引](../Sources/TAIO/AppSection.swift)、[应用服务](../Sources/TAIO/TAIOAppServices.swift)、[主面板](../Sources/TAIO/DashboardPanel.swift) | 共用工具分组、权限提示和面板状态。关闭不需要的采样。 |
| Finder 右键 | [Finder Sync](../Extensions/TAIOFinderSync/FinderSync.swift)、[菜单协议](../Sources/TAIO/FinderMenuProtocol.swift) | 扩展构造菜单并传递请求，主应用核验目录、授权和选区。 |
| 菜单栏管理 | [排序策略](../Sources/TAIO/MenuBarLayoutPolicy.swift)、[执行与回读](../Sources/TAIO/MenuBarManager.swift) | 缓存定义顺序。先处理跨区项，再保留有序后缀，依次向左插入。每次移动后读取新位置。 |
| 窗口与快捷键 | [窗口管理](../Sources/TAIO/WindowManager.swift)、[切换器](../Sources/TAIO/ITabController.swift)、[菜单读取](../Sources/TAIO/FlyKeyMenuReader.swift) | 以具体进程和窗口为目标，原生菜单打开时收起预览，取消过期请求。 |
| 截图、长图与录屏 | [捕获协调](../Sources/TAIO/CaptureCoordinator.swift)、[长图拼接](../Sources/TAIO/LongScreenshot.swift) | 截图尽早定格。长图按实际位移拼接，保留固定区域一次，无法判断时保留已有结果。 |
| 剪贴板 | [历史管理](../Sources/TAIO/ClipboardStore.swift) | 后台处理图片，串行保存，粘贴前核对前台应用与剪贴板版本。 |
| 磁盘与应用 | [目录分析](../Sources/TAIO/DiskScanner.swift)、[关联分析](../Sources/TAIO/ApplicationsStore.swift) | 限制结果数量，标明不完整扫描和弱关联，回收前重验文件身份。 |
| 垃圾筛选 | [扫描范围](../Sources/TAIO/JunkLocations.swift)、[遍历](../Sources/TAIO/JunkScanner.swift)、[保护规则](../Sources/TAIO/JunkPolicy.swift)、[临时索引](../Sources/TAIO/JunkIndex.swift) | 按需扫描，默认不限时间。SQLite 临时索引保存文件路径、元数据和本次勾选状态，每页 200 项。默认仅清理当前范围推荐项，勾选后仅处理所选可清理项，取消选择后不清理。清理前重验文件身份和应用状态，只扣除已移走文件的分配块，保留当前页面。 |
| 归档 | [任务队列](../Sources/TAIO/ArchiveEngine.swift)、[ZIP](../Sources/TAIO/PasswordZIP.swift)、[7Z](../Sources/TAIO/SevenZip.swift) | 限制并发，拒绝异常路径，暂存完整结果后再交付，保护同名文件。 |
| 音频 | [设备](../Sources/TAIO/AudioHardware.swift)、[混音会话](../Sources/TAIO/AppMixer.swift)、[应用缓存](../Sources/TAIO/SoundCatalog.swift) | 区分最低音量和硬件静音。按应用保存偏好，按播放进程连接。面板关闭后停止信号检测。 |
| 界面语言 | [语言选择与资源读取](../Sources/TAIO/Localization.swift)、[翻译](../Sources/TAIO/Localization) | 启动时确定语言，Finder 使用主程序传来的语言代码。内部标识与显示文案分开。 |
| 监测、自动化与权限 | [系统监测](../Sources/TAIO/SystemMonitorEngine.swift)、[退出规则](../Sources/TAIO/AppOffStore.swift)、[权限中心](../Sources/TAIO/PermissionCenter.swift) | 限制后台工作，区分未知和拒绝授权，自动退出只发正常退出请求。 |

## 进程隔离

[打包脚本](../Scripts/package-workers.sh) 为七种只读任务分别创建应用内 XPC 服务。[入口](../Sources/TAIO/TAIOApp.swift) 在初始化界面前区分宿主与服务。[服务端](../Sources/TAIO/WorkerService.swift) 校验调用进程的用户和可执行文件位置，按角色接受 [请求](../Sources/TAIO/WorkerRequest.swift)。[宿主](../Sources/TAIO/WorkerRuntime.swift) 按请求编号处理取消、进度和超时，连接空闲 12 秒后释放。停止只在本次启动内有效，重启只检查连接，不重放工作。

| 独立服务 | 隔离范围 | 主程序保留的工作 |
| --- | --- | --- |
| 垃圾筛选 | 目录发现、遍历、生成 SQLite 索引 | 检查运行中的应用、接收索引、分页与确认回收 |
| 磁盘分析 | 遍历目录、统计文件与硬链接、导出目录树 | 重建目录树、可视化、回收前重验 |
| 应用管理 | 查找已安装应用、分析关联文件 | 选择与回收 |
| iDock 与 iTab | 批量读取窗口信息 | 悬停、快捷键、焦点跟踪、预览和激活 |
| iBar | 辅助功能菜单项及菜单右边界读取 | 状态栏按钮、窗口列表、排序和拖动 |
| 音频 | 枚举设备与播放应用 | 当前音量、静音、音频流、混音与设备写入 |
| 截图文字识别 | Vision 识别 | 冻结、截图、录屏和长图拼接 |

辅助功能权限只授予宿主时，窗口与菜单读取可回到原有后台队列。iTab 遇到没有窗口编号的应用也会使用本地窗口引用。XPC 超时或崩溃不会在宿主中重跑同一请求。Finder Sync 仍由系统单独加载。文件写入、全局输入及实时音频等宿主代码发生致命错误时，仍会影响主程序。

## 已知限制与验证顺序

1. **全局输入**。从其他应用点网页空白处返回 Chrome 时曾出现悬停失效，退出 KiriTray 后也能复现，原因未确定。需对照 Dock 切回、跨桌面、多屏、菜单栏整理和捕获结束后的行为。
2. **文件安全**。iCloud 和 WebDAV 已验证备用菜单。实体移动盘、SMB 重连、网络文件变化及多副本应用共用目录需扩大验证。加密 ZIP 暂不处理链接和扩展属性。
3. **音视频**。应用混音目前限兼容的双声道浮点输出。蓝牙、USB 切换、并行录屏、长时间音画同步、动态网页拼接与高分辨率导出峰值仍需实测。
4. **资源预算**。目标为关闭主窗后预热 60 秒，连续 10 分钟主进程物理占用中位数不超过 80 MiB、平均 CPU 不超过单核 1%。反复开关面板 30 轮后静置 60 秒，目标增量不超过 10 MiB。以上为目标，尚无完整验收数据。

## 构建边界

SwiftPM 构建主程序和电源辅助程序。Finder 扩展由打包脚本单独编译。CArchive 仅声明本项目使用的 macOS 系统 libarchive 接口。窗口匹配和菜单栏图标抓取涉及动态解析系统符号，系统升级时需要回归。当前脚本仅提供本机临时签名，未配置发行签名和公证。
