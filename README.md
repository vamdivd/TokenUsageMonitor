# Token 用量监控（macOS）

原生 SwiftUI + Swift Charts macOS 菜单栏与桌面应用，支持统一监控 **OpenAI（Codex 含历史归档）** 与 **Google（Antigravity 桌面端 + CLI）** 的本机及多机共享 Token 消耗、账号额度周期与会话上下文诊断。

## 核心能力（v1.6.3）

- **状态栏实时仪表与下拉面板**
  - 三柱式状态栏额度指示器（OpenAI / Gemini / Claude & GPT），支持多档标题样式与预警变色（≥80% 橙 / ≥90% 红）。
  - 下拉面板展示今日用量、OpenAI 周限额与 Google 双池（`Gemini`、`Claude & GPT`）的 5 小时/每周限额进度、**「今日分时 / 近7天」** 迷你图、来源占比与 **「今日 / 30天」** 活跃项目直达，打开主面板或设置后自动收起。
- **主面板四维分析（概览 / 项目 / 会话 / 模型）**
  - **今日 24 小时分时视图**：切换「今日」自动按 `00:00–24:00`（UTC+8）按小时拆解，配套「今日高峰时段」与「今日模型构成」卡片；图表支持 **「按来源 | 按类型 | 去缓存」** 三态堆叠、防丢焦悬停保持、气泡内就近直点「查看会话 →」及单击锁定 / 再点直达。
  - **双公司账号级共享额度估算**：拆分本机实测、已同步设备、未同步端估算与剩余可用轮次，并结合周消耗配速预测触顶日期；支持原生系统通知（80%/95% 预警与满血恢复提醒）。
  - **会话上下文膨胀诊断抽屉**：支持按项目、日期、小时时段、模型多维下钻及一键隐藏自动评审/子代理会话，右侧抽屉绘制每步上下文增长曲线。
- **多机同步与私密通道在线升级**
  - 通过 GitHub Secret Gist 自动同步各设备脱敏后的按小时统计（仅需 `gist` 权限，凭证本地 `0600` 权限存放且不进备份），支持云端同步同伴设备备注名与远端 Linux 同步脚本（`scripts/sync_agent.py`）。
  - 复用私密 Gist 分片通道实现应用内一键在线升级，下载前自动校验最新清单、核对 SHA-256 摘要与 `codesign` 代码签名后原子替换并重启。
- **桌面体验细节**
  - 支持全局快捷键 `⌥⌘T` 呼出/收起主面板、智能 Dock 模式（仅打开窗口时显示在 Dock 与 `⌘Tab`）、单价表自定义与当前视图 JSON 导出。

## 目录结构

```text
Sources/
  AppMain.swift           # 应用入口、窗口场景与系统通知代理
  Models.swift            # 数据模型、额度配速与多机快照结构
  UsageCollector.swift    # 只读解析 Codex / Antigravity 日志与额度接口
  UsageStore.swift        # 状态管理、定时刷新、下钻与同步/升级编排
  DashboardView.swift     # 主窗口（侧边栏、概览图表、项目/会话/模型页与诊断抽屉）
  PopoverView.swift       # 状态栏图标与下拉面板
  SettingsView.swift      # 设置窗口（显示、多机同步、设备管理与在线升级）
  GistSyncService.swift   # GitHub Secret Gist 同步客户端与脱敏处理
  AppUpdater.swift        # 私密 Gist 分片升级器（SHA-256 + codesign + 原子替换）
  GlobalHotkey.swift      # Carbon 全局快捷键（⌥⌘T）
  Theme.swift             # 配色、字体、格式化器与通用组件
  SnapshotRenderer.swift  # 离屏 PNG 渲染器（用于界面回归核验）
Resources/
  Info.plist              # 应用包元数据
  pricing.json            # 模型参考单价表
  AppIcon.icns            # 应用图标
scripts/
  build_app.sh            # 本机架构快速编译并安装至 ~/Applications
  package_dmg.sh          # 编译 arm64 + x86_64 通用二进制并打包 Universal DMG
  publish_update.py       # 打包并推送最新 .app 至私密 Gist 更新通道
  sync_agent.py           # 远端 Linux / 无桌面机器同步代理脚本
  gen_icon.swift          # 图标生成脚本
```

## 构建与运行

需要 macOS 14.0+ 与 Xcode Command Line Tools（`swiftc`）。

```bash
# 本机快速编译并安装到 ~/Applications/TokenUsageMonitor.app
bash scripts/build_app.sh

# 编译 Apple Silicon (arm64) + Intel (x86_64) 通用版并生成 dist/*.dmg
bash scripts/package_dmg.sh

# 命令行校验统计输出
~/Applications/TokenUsageMonitor.app/Contents/MacOS/TokenUsageMonitor --verify-cli

# 离屏渲染各视图 PNG 截图
~/Applications/TokenUsageMonitor.app/Contents/MacOS/TokenUsageMonitor --snapshot /tmp/shots
```

## 隐私与安全设计

- **只读采集**：Codex / Antigravity 本地 SQLite 数据库仅以 `SQLITE_OPEN_READONLY` 打开，不修改原始日志。
- **脱敏同步**：同步至私密 Gist 的设备文件仅含按小时聚合的 Token 计数与脱敏标题（自动剥离类 Token/JWT/URL 查询参数），不上传对话正文与源码。
- **本地凭证隔离**：GitHub Token 仅保存在 `~/Library/Application Support/TokenUsageMonitor/.gist-credentials.json`（目录 `0700`、文件 `0600` 并标记跳过备份）。
