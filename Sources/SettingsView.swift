import SwiftUI
import AppKit

struct SettingsView: View {
    @ObservedObject var store: UsageStore
    var previewConnected: Bool = false

    enum Pane: Hashable { case general, sync, data }
    @ViewState private var pane: Pane

    init(store: UsageStore, previewConnected: Bool = false, initial: Pane = .general) {
        self.store = store
        self.previewConnected = previewConnected
        self._pane = ViewState(initialValue: initial)
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("设置分类", selection: $pane) {
                Text("通用").tag(Pane.general)
                Text("设备与更新").tag(Pane.sync)
                Text("数据").tag(Pane.data)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 306)
            .padding(.vertical, 13)
            Divider()
            switch pane {
            case .general: general
            case .sync: sync
            case .data: data
            }
        }
        .frame(width: 550, height: min(710, (NSScreen.main?.visibleFrame.height ?? 820) - 90))
        .environment(\.locale, Locale(identifier: "zh_CN"))
    }

    private var general: some View {
        Form {
            Section {
                Picker("界面视图", selection: $store.viewMode) {
                    ForEach(ViewMode.allCases) { Text($0.settingsLabel).tag($0) }
                }
                Picker("菜单栏显示", selection: $store.menuBarStyle) {
                    ForEach(MenuBarDisplayStyle.allCases) { Text($0.label).tag($0) }
                }
                Picker("Dock 与 ⌘Tab", selection: $store.dockMode) {
                    ForEach(DockVisibilityMode.allCases) { Text($0.label).tag($0) }
                }
            } header: {
                Text("外观")
            } footer: {
                Text("简洁视图默认突出剩余额度、重置时间、今日用量与近期趋势；可随时在主窗口工具栏或菜单栏一键切换专业视图，系统会自动记住选择。")
                    .font(.caption).fixedSize(horizontal: false, vertical: true)
            }
            Section {
                Toggle("监控 Claude & GPT 共享额度", isOn: Binding(
                    get: { store.monitorPartnerQuota }, set: store.setPartnerMonitoring))
                    .toggleStyle(.switch)
            } header: {
                Text("Antigravity")
            } footer: {
                Text("此开关随多机同步共享。关闭后停止监控和提醒，保留历史记录。Gemini 额度和各模型的 Token 统计不受影响。")
                    .font(.caption).fixedSize(horizontal: false, vertical: true)
            }

            Section("快捷键与通知") {
                Toggle("按 ⌥⌘T 显示或隐藏主窗口", isOn: $store.globalHotkeyEnabled)
                    .toggleStyle(.switch)
                Toggle("额度预警与重置通知", isOn: $store.quotaNotificationsEnabled)
                    .toggleStyle(.switch)
                Toggle("登录时自动启动", isOn: Binding(
                    get: { store.launchAtLogin },
                    set: { store.setLaunchAtLogin($0) }
                ))
                .toggleStyle(.switch)
            }

            Section {
                Toggle("消耗过快提醒", isOn: $store.paceNotificationsEnabled)
                    .toggleStyle(.switch)
                Toggle("疑似缩水提醒（同进度用量下降）", isOn: $store.progressNotificationsEnabled)
                    .toggleStyle(.switch)
                Picker("下降幅度", selection: $store.progressThreshold) {
                    ForEach(ProgressComparison.thresholds, id: \.self) { value in
                        Text("至少 " + String(value) + "%").tag(value)
                    }
                }
                .disabled(!store.progressNotificationsEnabled)
            } header: {
                Text("额度变化")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("比匀速多用至少 10 个百分点，且按最近的速度预计提前至少 10% 的周期用完时，提醒消耗过快。")
                    Text("疑似缩水会对照前 3 轮的可比记录。Codex 按速度折算后判断，模式不全时暂停提醒。两个进度点都通过复核后，每个窗口每轮最多通知一次。")
                    if let warning = store.notificationWarning, store.progressNotificationsEnabled || store.paceNotificationsEnabled {
                        Text(warning).foregroundStyle(Palette.decrease)
                    }
                }
                .font(.caption).fixedSize(horizontal: false, vertical: true)
            }
            .onAppear { store.checkNotificationStatus() }

            Section("导航") {
                LabeledContent("切换简洁 / 专业视图", value: "⇧⌘M")
                LabeledContent("切换专业页面", value: "⌘1 至 ⌘5")
                LabeledContent("刷新用量", value: "⌘R")
            }
        }
        .formStyle(.grouped)
    }

    private var sync: some View {
        Form {
            Section {
                LabeledContent("当前版本  v\(AppUpdater.currentVersion)") {
                    if store.isCheckingUpdate || store.isUpdatingApp {
                        ProgressView().controlSize(.small)
                    }
                    Button("检查更新") { store.checkForUpdatesNow() }
                        .disabled(store.isCheckingUpdate || store.isUpdatingApp)
                    if let ready = store.availableUpdate {
                        Button(store.isUpdatingApp ? "正在安装…" : "重启安装 v\(ready.version)") {
                            store.installAvailableUpdate()
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(store.isCheckingUpdate || store.isUpdatingApp)
                    }
                }
                if !store.updateStatusText.isEmpty {
                    Label(store.updateStatusText, systemImage: store.updateStatusIsError
                          ? "exclamationmark.triangle" : (store.availableUpdate == nil ? "info.circle" : "checkmark.seal"))
                        .font(.callout)
                        .foregroundStyle(store.updateStatusIsError ? Color(nsColor: .systemRed) : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } header: {
                Text("在线升级")
            } footer: {
                Text("每 30 分钟检查 GitHub 正式版，自动下载并校验。点击「重启安装」后才会更新，无需登录。")
                    .font(.caption).fixedSize(horizontal: false, vertical: true)
            }
            if store.isGitHubConnected || previewConnected {
                connectedSyncSection
            } else {
                unconnectedSyncSection
            }
        }
        .formStyle(.grouped)
    }

    private var data: some View {
        Form {
            Section {
                Toggle("每 5 分钟查询 Codex 额度", isOn: $store.codexPollingEnabled)
                    .toggleStyle(.switch)
                if store.codexPollingEnabled {
                    LabeledContent("账号额度") {
                        Text(store.readingCodexQuota ? "正在查询…" : store.codexQueryStatus)
                            .font(.caption).foregroundStyle(.secondary)
                        Button("立即查询") { store.requestCodexQuota(.manual) }
                            .disabled(store.readingCodexQuota)
                    }
                }
            } header: {
                Text("Codex 额度")
            } footer: {
                Text("使用本机已登录的 Codex 查询，打开菜单时会刷新过期读数。关闭后仍可从日志和同步设备读取额度。")
                    .font(.caption).fixedSize(horizontal: false, vertical: true)
            }
            Section("日志扫描") {
                Picker("自动刷新", selection: $store.refreshIntervalSeconds) {
                    Text("每 15 秒").tag(15)
                    Text("每 30 秒").tag(30)
                    Text("每分钟").tag(60)
                    Text("每 5 分钟").tag(300)
                }
                LabeledContent("上次扫描") {
                    Text(store.lastScanSummary).font(.caption).foregroundStyle(.secondary)
                    Button("重新索引") { store.refresh(force: true) }
                        .disabled(store.isRefreshing)
                        .help("重新读取全部本机日志并重建解析缓存，保留原始日志和额度历史。")
                }
            }
            Section {
                LabeledContent("Codex") {
                    let rawCodex = UsageCollectorEngine.codexHome
                    let home = NSHomeDirectory()
                    let displayCodex = rawCodex.hasPrefix(home) ? "~" + rawCodex.dropFirst(home.count) : rawCodex
                    Text(displayCodex).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                }
                LabeledContent("Antigravity") {
                    Text("~/.gemini/antigravity").foregroundStyle(.secondary)
                }
                Toggle("采集 Claude Code 本地会话 (~/.claude)", isOn: $store.monitorClaudeCode)
                    .toggleStyle(.switch)
                Toggle("采集 Gemini CLI 本地会话 (~/.gemini/tmp)", isOn: $store.monitorGeminiCLI)
                    .toggleStyle(.switch)
            } header: {
                Text("数据来源")
            } footer: {
                Text("Claude Code 与 Gemini CLI 仅统计 Token、缓存与等效成本，不混入 Codex 或 Antigravity 的共享额度校准。")
                    .font(.caption).fixedSize(horizontal: false, vertical: true)
            }
            Section {
                LabeledContent("API 参考单价") {
                    Button("编辑 pricing.json…") { store.openPricingFile() }
                }
                LabeledContent("导出与报表") {
                    Menu("导出数据…") {
                        ForEach(UsageExportFormat.allCases) { fmt in
                            Button(fmt.label) { store.exportData(fmt) }
                        }
                        Divider()
                        Button("复制 Markdown 摘要到剪贴板") { store.copyMarkdownSummary() }
                    }
                    .fixedSize()
                }
            } header: {
                Text("单价与导出")
            } footer: {
                Text("\(CostEstimateCopy.summary)\(CostEstimateCopy.formula)。")
                    .font(.caption).fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
    }

    // MARK: Unconnected One-Click Wizard

    private var unconnectedSyncSection: some View {
        Section {
            LabeledContent("本机名称") {
                TextField("", text: $store.localDeviceName, prompt: Text("例如：MacBook Pro"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 240)
            }

            LabeledContent("连接账号") {
                if store.isSyncingGist {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在验证并自动配对账本…")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                } else if store.awaitingBrowserToken {
                    HStack(spacing: 8) {
                        Button("粘贴并完成连接") {
                            store.pasteTokenFromClipboardAndConnect()
                        }
                        .buttonStyle(.borderedProminent)

                        Button("取消") {
                            store.cancelAwaitingBrowserToken()
                        }
                    }
                } else {
                    HStack(spacing: 8) {
                        Button("在 GitHub 生成…") {
                            store.startOneClickGitHubSetup()
                        }
                        .buttonStyle(.borderedProminent)

                        Button("粘贴 Token") {
                            store.pasteTokenFromClipboardAndConnect()
                        }

                        if !store.gistId.isEmpty {
                            Button("迁入旧钥匙串凭证") {
                                store.migrateLegacyKeychainToken()
                            }
                        }
                    }
                }
            }

            if !store.gistStatusText.isEmpty {
                Text(store.gistStatusText)
                    .font(.system(size: 11.5))
                    .foregroundStyle(store.gistStatusIsError ? Color(nsColor: .systemRed) : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("多机同步")
        } footer: {
            Text("在 GitHub 生成仅含 gist 权限的 Token，复制后返回此窗口完成连接。在其他设备使用同一账号即可配对。同步内容包含小时统计、额度读数、Claude & GPT 额度开关、设备名、项目路径、分支和脱敏标题。标题可能取自首条消息。")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Connected Clean Section

    private var connectedSyncSection: some View {
        Section {
            LabeledContent("GitHub 账号") {
                HStack(spacing: 8) {
                    Dot(color: Color(nsColor: .systemGreen), size: 7)
                    Text(store.githubUsername.isEmpty ? "已连接" : "@\(store.githubUsername)")
                        .font(.system(size: 12.5, weight: .medium))
                    Button("断开") {
                        store.disconnectGitHub()
                    }
                    .controlSize(.small)
                }
            }

            Toggle("自动同步多台设备", isOn: $store.gistSyncEnabled)
                .toggleStyle(.switch)

            LabeledContent("本机名称") {
                TextField("", text: $store.localDeviceName, prompt: Text("例如：MacBook Pro"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 220)
            }

            LabeledContent("同步状态") {
                HStack(spacing: 10) {
                    Text(syncStatusSummary)
                        .font(.system(size: 11.5))
                        .foregroundStyle(store.gistStatusIsError ? Color(nsColor: .systemRed) : .secondary)
                        .lineLimit(1)
                    Button(store.isSyncingGist ? "同步中…" : "立即同步") {
                        store.syncGistNow(silent: false)
                    }
                    .disabled(store.isSyncingGist)
                }
            }

            let peerDevices = (store.overview?.devices ?? []).filter { !$0.isLocal }
            if !peerDevices.isEmpty {
                LabeledContent("同伴设备") {
                    VStack(alignment: .trailing, spacing: 6) {
                        ForEach(peerDevices) { dev in
                            if store.editingAliasDeviceId == dev.deviceId {
                                HStack(spacing: 6) {
                                    TextField("", text: $store.aliasDraftText, prompt: Text(dev.effectiveRawName))
                                        .labelsHidden()
                                        .textFieldStyle(.roundedBorder)
                                        .frame(width: 138)
                                    Button("保存") {
                                        store.savePeerAlias(deviceId: dev.deviceId, rawName: dev.effectiveRawName)
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)
                                    Button("取消") {
                                        store.cancelEditingPeerAlias()
                                    }
                                    .controlSize(.small)
                                }
                            } else if store.confirmingDeleteDeviceId == dev.deviceId {
                                HStack(spacing: 6) {
                                    Text("确认移除 \(dev.deviceName)？")
                                        .font(.system(size: 11))
                                        .foregroundStyle(Color(nsColor: .systemOrange))
                                    Button("确认", role: .destructive) {
                                        store.removePeerDevice(dev.deviceId)
                                    }
                                    .controlSize(.small)
                                    Button("取消") {
                                        store.confirmingDeleteDeviceId = nil
                                    }
                                    .controlSize(.small)
                                }
                            } else {
                                HStack(spacing: 6) {
                                    Dot(
                                        color: dev.isStale()
                                            ? Color(nsColor: .systemOrange)
                                            : Color(nsColor: .systemGreen),
                                        size: 6
                                    )
                                    Text(dev.deviceName)
                                        .font(.system(size: 11.5, weight: .medium))
                                    if dev.deviceName != dev.effectiveRawName {
                                        Text("(\(dev.effectiveRawName))")
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(.tertiary)
                                    }
                                    Text("· \(dev.isStale() ? "超24h未上报" : Formatters.relative(dev.lastSyncedAt))")
                                        .font(.system(size: 11))
                                        .foregroundStyle(dev.isStale() ? Color(nsColor: .systemOrange) : .secondary)
                                    Button("备注") {
                                        store.beginEditingPeerAlias(deviceId: dev.deviceId, currentName: dev.deviceName)
                                    }
                                    .controlSize(.mini)
                                    Button("移除") {
                                        store.confirmingDeleteDeviceId = dev.deviceId
                                    }
                                    .controlSize(.mini)
                                }
                            }
                        }
                    }
                }
            }

            LabeledContent("远端机器") {
                Button("复制同步命令") {
                    store.copyRemoteSyncSetupCommand()
                }
                .controlSize(.small)
            }
        } header: {
            Text("多机同步")
        } footer: {
            Text("同步内容包括按小时统计的用量、额度读数、设备名、项目路径、分支和脱敏标题。标题可能来自首条消息，连接前请确认这些信息可共享。")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
    }

    private var syncStatusSummary: String {
        if !store.gistStatusText.isEmpty {
            return store.gistStatusText
        }
        if let d = store.lastGistSyncDate {
            let peerInfo = store.syncedPeerCount > 0 ? " · 共 \(store.syncedPeerCount + 1) 台设备" : ""
            return "上次同步 \(Formatters.relative(d))\(peerInfo)"
        }
        return store.gistSyncEnabled ? "待同步" : "已暂停"
    }
}
