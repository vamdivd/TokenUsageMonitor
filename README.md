# Token 用量监控（macOS）

原生 SwiftUI + Swift Charts macOS 菜单栏与桌面应用，支持统一监控 **OpenAI（Codex 含历史归档）** 与 **Google（Antigravity 桌面端 + CLI）** 的本机及多机共享 Token 消耗、账号额度周期与会话上下文诊断。

## v1.8.0 · 主窗口、菜单栏与额度趋势

- **概览**　总用量、今日用量、缓存命中率和等效成本与趋势图放在一起。下方按账号展示有读数的额度池。窗口宽度足够且两轮用法可比时，圆环旁显示估算满额较上一轮的变化。点击某一轮的圆环或侧栏进度条，直接查看对应额度历史。展开「用量明细」可看本机、同步设备和可用的估算值。当前额度反映整个账号，不受搜索、设备和时间范围筛选影响。
- **每周与 5 小时限额**　同一套餐的两个窗口分开上报时，界面保留另一窗口尚未结束的最近读数。悬停查看采样时间。补显示的读数沿用原始时间，不会作为新观测上传。较早的读数可能落后于本机累计用量。
- **额度历史**　有三轮以上记录时，趋势图围绕选中周期展示最多 12 轮，可点选柱子或用左右箭头逐轮查看。切换「估算满额 / 已记录」区分估算容量与实际采集量。缺少全部满额估算时只显示已记录量。明细表仍保留全部已采集周期和 JSON 导出。
- **菜单栏**　今日摘要和各窗口留在面板上方。「趋势」「来源」「项目」原位切换，选择项目可进入会话列表。较矮屏幕可滚动内容，底部保留打开主窗口、设置和退出。
- **窗口与快捷键**　侧栏分开页面导航、来源与设备筛选。会话详情打开时，窄表格把模型和项目放到标题下方。用 ⌘1 至 ⌘5 切换概览、额度历史、项目、会话和模型。用 ⌘R 刷新，在已启用同步时也会同步设备。⌘, 打开设置，分为「通用」「设备与更新」「数据」。
- **可读性**　浅色与深色外观分别调整表面色和文字对比度。选中项、精确用量、重置时间和缺失值有明确的文字或辅助功能标签。可参考 [Apple 的 macOS 设计指南](https://developer.apple.com/design/human-interface-guidelines/designing-for-macos) 与 [图表指南](https://developer.apple.com/design/human-interface-guidelines/charts)。

## v1.7.1 · 日志续读、多机统计与升级保护

- **菜单栏**　下拉面板的 Codex 周限额与 5 小时限额旁会显示本轮已记录的 Token 简写。悬停可看完整数字，点击数字直达对应周期详情。窗口已过期或缺少用量时不展示数字。
- **刷新**　设置 → 数据 → 日志扫描显示扫描耗时与文件数量。「缓存」表示文件未变，「续读」表示已核对旧内容并只解析新增的 Codex 记录，「重读」包括新文件和需要完整解析的日志。「待读」表示读取失败或文件在扫描时发生变化。可用「重新索引」从原始日志重建本机缓存。
- **存储**　首次启动会在应用支持目录建立 `parse-cache-v8.sqlite`。每个日志单独保存，后续只写入有变化的行。保留旧版 JSON 缓存以便回退。续读时仍会对之前的字节计算 SHA-256。日志被截断、替换、改写，或上次末行未换行时，会完整解析。Antigravity 文件发生变化后仍按完整文件处理。
- **用量**　Codex 概览从周期内的调用记录计算已记录 Token。没有额度百分比的调用也计入，首次和末次观测之外的用量不参与校准。当前周期样本不足 5 个百分点时，概览可沿用同套餐、同窗口的历史校准值。额度历史页只用该轮样本估算满额。
- **多机**　Mac 和 Python 采集端按来源与会话 ID 去重，优先保留调用更多的副本，调用数相同则取修改时间较新的副本。合并设备时，调用数相同优先保留本机精确时间。只有导出时间改变且上次上传未满一小时时，若能从 Gist 读到完整的本机快照，则跳过本次写入，照常读取其他设备、备注和版本信息。新的额度观测仍会触发写入。
- **升级**　安装前重新读取版本清单，核对私密通道、分片编号和长度、压缩包大小、SHA-256、应用标识、版本、架构与签名。若清单已撤回或无法读取，取消安装。替换失败或 macOS 拒绝启动请求时尝试恢复旧包。启动请求已被接受后发生的运行时崩溃不在回退范围内。
- **信任范围**　发布分片采用 Base64 编码。现有构建使用本地临时签名，清单和分片均由同一 GitHub 账号控制。完整性校验不能独立认证发布者，请只连接自己信任的账本和更新通道。

## v1.7.0 · 额度历史

从菜单栏的时钟按钮或主窗口侧栏打开「额度历史」。选择 Codex、Gemini 或 Claude & GPT，再按每周、5 小时切换。点选一行可以查看本机和已同步设备的 Token 数、估算满额、所用样本及与上一轮的差值。横条按当前列表中最大的估算满额缩放。没有上报的窗口不会凭空补齐。

| 页面字段 | 含义 |
| --- | --- |
| 已记录 Token | 周期内已采集的输入、缓存读写和输出合计。推理 Token 不重复相加。设备间按提供方和会话 ID 去重。 |
| 末次已用 | 该窗口最后一次有效观测的使用百分比。窗口结束不自动补成 100%。 |
| 估算满额 Token | 样本 Token × 100 ÷ 样本对应的使用百分点。反映当时用法，服务端未提供固定的 Token 上限。 |
| 较上一轮 | 当前与紧邻上一轮的满额估算之差占上一轮的比例。仅在两轮都有估算时显示。 |
| 仅数值差 | 样本、套餐或使用构成不满足比较条件。不能据此判断额度缩水。 |
| 未采到 / — | 有额度读数但缺少对应用量，或样本不足。 |

### 怎样判断变化

- 按额度池、窗口时长和重置时间分组。重置时间偏差在 60 秒内合并。窗口为左闭右开区间，遇到更早开始的新窗口，会截断旧窗口并标为「提前切换」。Google 空闲期间不断滚动的零使用窗口不进入历史。
- 本机采样只取连续递增或持平的区间，间隔上限 30 分钟。每段按首个观测之后、最后观测为止的用量计数，至少跨 1 个百分点。同步设备在同一时段有活动时，整个重叠段退出本机校准。
- 本机有效跨度不足 20 个百分点且有同步用量时，若首读不超过 5%、末读至少 5%、两者相差至少 4 个百分点，可用周期内截至末读的已知用量除以末读比例做多机粗估。对明显回跳的读数停止粗估。远端只有小时汇总，整小时按中点归入周期，边界附近存在误差。
- 有效覆盖不足 5 个百分点时不推算满额。直接比较要求两轮覆盖均至少 20 个百分点、套餐明确且相同、计算方式一致、同一模型各占至少 80% 的样本 Token、缓存读取占比相差不超过 10 个百分点、输出占比相差不超过 5 个百分点。阈值是本应用的经验规则。
- 即使用法相近，模型计费权重、长上下文、未同步设备、切换账号等也会影响估算。建议连续观察多轮。历史页始终使用已启用的全部设备，不受项目、搜索和用量页的日期筛选影响。
- Codex 历史从现有日志重建，支持 `CODEX_HOME`、归档及双窗口。Google 采样及已收到的同伴读数在本地分别最多保留 180 天、每份最多 40,000 条。只有连接中的设备会计入统计，过去未被采集的读数无法恢复。

## 核心能力

- **状态栏实时仪表与下拉面板**
  - 三柱式状态栏额度指示器（OpenAI / Gemini / Claude & GPT），支持多档标题样式与预警变色（≥80% 橙 / ≥90% 红）。
  - 下拉面板展示今日用量、OpenAI 可用限额窗口与 Google 双池（`Gemini`、`Claude & GPT`）的 5 小时/每周限额进度、**「今日分时 / 近7天」** 迷你图、来源占比与 **「今日 / 30天」** 活跃项目直达，打开主面板或设置后自动收起。
- **主面板（概览 / 额度历史 / 项目 / 会话 / 模型）**
  - **今日 24 小时分时视图**：切换「今日」自动按 `00:00–24:00`（UTC+8）按小时拆解，配套「今日高峰时段」与「今日模型构成」卡片；图表支持 **「按来源 | 按类型 | 去缓存」** 三态堆叠、防丢焦悬停保持、气泡内就近直点「查看会话 →」及单击锁定 / 再点直达。
  - **双公司账号级共享额度估算**：拆分本机实测、已同步设备、未同步端估算与剩余可用轮次，并结合周消耗配速预测触顶日期；支持原生系统通知（80%/95% 预警与满血恢复提醒）。
  - **会话上下文膨胀诊断抽屉**：支持按项目、日期、小时时段、模型多维下钻及一键隐藏自动评审/子代理会话，右侧抽屉绘制每步上下文增长曲线。
- **多机同步与私密通道在线升级**
  - 通过 GitHub Secret Gist 自动同步各设备脱敏后的按小时统计（仅需 `gist` 权限，凭证本地 `0600` 权限存放且不进备份），支持云端同步同伴设备备注名与远端 Linux 同步脚本（`scripts/sync_agent.py`）。
  - 复用私密 Gist 分片通道实现应用内一键在线升级，下载前自动校验最新清单、核对 SHA-256 摘要与 `codesign` 代码签名后替换并重启。
- **桌面体验细节**
  - 支持全局快捷键 `⌥⌘T` 呼出/收起主面板、智能 Dock 模式（仅打开窗口时显示在 Dock 与 `⌘Tab`）、单价表自定义与当前视图 JSON 导出。

## 目录结构

```text
Sources/
  AppMain.swift           # 应用入口、窗口场景与系统通知代理
  Models.swift            # 数据模型、额度配速与多机快照结构
  QuotaHistory.swift      # 周期归组、样本校准及可比性判断
  QuotaHistoryView.swift  # 额度历史、趋势及逐轮对比
  CurrentQuotas.swift     # 当前额度窗口与可展开的用量明细
  UsageCollector.swift    # 只读解析 Codex / Antigravity 日志与额度接口
  SessionCache.swift      # 逐日志 SQLite 缓存与 Codex 续读状态
  UsageStore.swift        # 状态管理、定时刷新、下钻与同步/升级编排
  DashboardView.swift     # 主窗口（侧边栏、概览图表、项目/会话/模型页与诊断抽屉）
  PopoverView.swift       # 状态栏图标与下拉面板
  SettingsView.swift      # 设置窗口（显示、多机同步、设备管理与在线升级）
  GistSyncService.swift   # GitHub Secret Gist 同步客户端与脱敏处理
  AppUpdater.swift        # 私密 Gist 分片升级器（SHA-256 + codesign + 替换重启）
  GlobalHotkey.swift      # Carbon 全局快捷键（⌥⌘T）
  Theme.swift             # 配色、字体、格式化器与通用组件
  SnapshotRenderer.swift  # 离屏 PNG 渲染器（用于界面回归核验）
Resources/
  Info.plist              # 应用包元数据
  pricing.json            # 模型参考单价表
  AppIcon.icns            # 应用图标
scripts/
  build_common.sh         # 共用构建、签名与安装步骤
  test.sh                 # 运行 Swift 与 Python 离线回归测试
  benchmark.sh            # 在临时目录生成 201 个模拟日志，测量扫描与追加开销
  build_app.sh            # 本机架构快速编译并安装至 ~/Applications
  package_dmg.sh          # 编译 arm64 + x86_64 通用二进制并打包 Universal DMG
  publish_update.py       # 打包并推送最新 .app 至私密 Gist 更新通道
  sync_agent.py           # 远端 Linux / 无桌面机器同步代理脚本
  gen_icon.swift          # 图标生成脚本
```

## 构建与运行

需要 macOS 14.0+ 与 Xcode Command Line Tools（`swiftc`）。

```bash
# 仅构建，不替换已安装版本。两个构建脚本均支持 --no-install
bash scripts/build_app.sh --no-install
bash scripts/package_dmg.sh --no-install

# 本机快速编译并安装到 ~/Applications/TokenUsageMonitor.app
bash scripts/build_app.sh

# 编译 Apple Silicon (arm64) + Intel (x86_64) 通用版并生成 dist/*.dmg
bash scripts/package_dmg.sh

# 命令行校验统计输出
~/Applications/TokenUsageMonitor.app/Contents/MacOS/TokenUsageMonitor --verify-cli

# 输出全部本机额度历史。添加 --with-cached-peers 后纳入本地同伴缓存，不请求 Gist
dist/TokenUsageMonitor.app/Contents/MacOS/TokenUsageMonitor --quota-history --with-cached-peers

# 渲染额度历史页面
dist/TokenUsageMonitor.app/Contents/MacOS/TokenUsageMonitor --snapshot-quota /tmp/quota-shots

# 离线测试使用临时目录、模拟日志和模拟 GitHub 响应，需要 Python 3.8+
bash scripts/test.sh

# 额外核验构建产物的应用标识、版本和可用架构
bash scripts/test.sh "$PWD/dist/TokenUsageMonitor.app"

# 独立性能测试，测量初次扫描、无变化刷新、连续 7 次追加的中位耗时、重启后读取
bash scripts/benchmark.sh

# 离屏渲染各视图 PNG 截图
~/Applications/TokenUsageMonitor.app/Contents/MacOS/TokenUsageMonitor --snapshot /tmp/shots
```

两个构建脚本默认会安装到 `~/Applications`。构建过程使用系统临时目录签名，避免同步目录在签名时加入 Finder 元数据。安装包采用本地临时签名，未经 Apple 公证。从 v1.7.0 或更早版本首次升级时会重建日志解析缓存，不会改写原始日志。

历史导出按时间倒序排列。日期使用 ISO 8601，`period` 以分钟表示，界面按 UTC+8 展示。`recordedTokens` 是已记录数量，`estimatedCapacity` 是估算满额，`rawChangePercent` 是原始变化百分比，`changePercent` 仅在两轮可比较时出现。估算不可用时省略相应字段。

## 远端单次同步

在远端机器的仓库根目录运行以下命令。Python 脚本本身不安装定时任务，若需要定时同步，可在首次交互式连接后使用系统调度器重复调用。

```bash
python3 scripts/sync_agent.py --dry-run
python3 scripts/sync_agent.py --gist-id "$TOKEN_USAGE_GIST_ID"  # 变量设为已有账本 ID，留空则自动发现或创建
```

首次使用时按提示输入具有 gist 权限的 GitHub Token。设置 → 设备与更新中的「复制同步命令」会填入账本 ID，不包含 Token。只在属于同一用量账号的设备之间共享账本。

## 隐私与安全设计

- **只读采集**：Codex / Antigravity 本地 SQLite 数据库仅以 `SQLITE_OPEN_READONLY` 打开，不修改原始日志。
- **同步字段**：设备快照含小时计数、模型、设备名、会话 ID、标题、项目名与路径、Git 分支和额度读数等元数据。无标题时可能取第一条用户消息的开头。常见凭证模式及标题中的 URL 查询参数会被过滤，仍需留意敏感项目名称。额度历史明细只在本地计算。
- **本地凭证隔离**：macOS 应用将 GitHub Token 保存在 `~/Library/Application Support/TokenUsageMonitor/.gist-credentials.json`（文件 `0600` 并标记跳过备份）。Python 端交互输入的 Token 保存在 `~/.config/token-usage-monitor/credentials.json`。
