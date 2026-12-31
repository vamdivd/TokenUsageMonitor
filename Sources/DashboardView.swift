import SwiftUI
import Charts

extension ProjectRow { var providerKey: String { providers.joined(separator: ",") } }

// MARK: - Root

struct DashboardView: View {
    @ObservedObject var store: UsageStore

    @ViewState private var visibility = NavigationSplitViewVisibility.all

    var body: some View {
        Group {
            if store.viewMode == .simple {
                SimpleDashboardView(store: store)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                NavigationSplitView(columnVisibility: $visibility) {
                    SidebarView(store: store)
                        .navigationSplitViewColumnWidth(min: 214, ideal: 230, max: 274)
                } detail: {
                    DetailRouter(store: store)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .navigationTitle(store.viewMode == .simple ? "Token 用量" : (store.page?.title ?? "概览"))
        .navigationSubtitle(subtitle)
        .modifier(DashboardSearch(store: store))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Picker("视图模式", selection: $store.viewMode) {
                    ForEach(ViewMode.allCases) { mode in
                        Text(mode.shortLabel).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .fixedSize()
                .help("切换简洁视图与专业视图（自动记住选择，⇧⌘M）")
            }
            if store.viewMode == .pro && store.page != .quotaHistory {
                if visibility == .detailOnly || store.providerFilter != .all {
                    ToolbarItem(placement: .primaryAction) {
                        Picker("来源", selection: $store.providerFilter) {
                            ForEach(ProviderFilter.allCases) { Text($0.label).tag($0) }
                        }
                        .pickerStyle(.menu)
                        .fixedSize()
                        .help("筛选来源")
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Picker("时间范围", selection: $store.daysWindow) {
                        ForEach(DaysWindow.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .fixedSize()
                }
            }
            if store.viewMode == .pro {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        if store.page == .quotaHistory {
                            Button("导出额度历史 JSON…") {
                                store.exportQuotaHistory()
                            }
                            .disabled(store.visibleCycles.isEmpty)
                        } else {
                            ForEach(UsageExportFormat.allCases) { fmt in
                                Button(fmt.label) {
                                    store.exportData(fmt)
                                }
                            }
                            Divider()
                            Button("复制 Markdown 统计摘要") {
                                store.copyMarkdownSummary()
                            }
                        }
                    } label: {
                        Label("导出", systemImage: "square.and.arrow.up")
                    }
                    .help("导出当前筛选视图数据或复制 Markdown 摘要 (⇧⌘E)")
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    store.refreshAndSync()
                } label: {
                    Label("刷新", systemImage: "arrow.clockwise")
                }
                .disabled(store.isRefreshing || store.isSyncingGist)
                .help("刷新用量并同步已连接设备 (⌘R)")
            }
            if store.viewMode == .simple {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        store.openSettingsFrontmost()
                    } label: {
                        Label("设置", systemImage: "gearshape")
                    }
                    .help("打开设置 (⌘,)")
                }
            }
        }
        .environment(\.locale, Locale(identifier: "zh_CN"))
    }

    private var subtitle: String {
        if store.viewMode == .simple {
            guard let ov = store.overview ?? store.snapshot else { return "正在读取本地日志…" }
            let upd = "更新于 \(Formatters.timeOnly.string(from: ov.generatedAt))"
            if ov.devices.count > 1 {
                return "简洁视图 · \(ov.devices.count) 台设备 · \(upd)"
            }
            return "简洁视图 · \(upd)"
        }
        guard let s = store.snapshot else { return "正在读取本地日志…" }
        let upd = "更新于 \(Formatters.timeOnly.string(from: s.generatedAt))"
        if store.page == .quotaHistory {
            return "所有已连接设备 · UTC+8 · \(upd)"
        }
        if s.devices.count > 1 {
            let devDesc = store.deviceFilter == "all"
                ? "\(s.devices.count) 台设备"
                : (s.devices.first(where: { $0.deviceId == store.deviceFilter })?.deviceName ?? "单台设备")
            return "\(store.daysWindow.longLabel) · \(devDesc) · \(s.matchedSessions) 个会话 · \(upd)"
        }
        return "\(store.daysWindow.longLabel) · \(s.matchedSessions) 个会话 · \(upd)"
    }
}

private struct DashboardSearch: ViewModifier {
    @ObservedObject var store: UsageStore
    @ViewBuilder func body(content: Content) -> some View {
        if store.viewMode == .simple || store.page == .quotaHistory {
            content
        } else {
            content.searchable(text: $store.search, placement: .toolbar, prompt: "搜索项目、会话、分支、模型或 ID")
        }
    }
}

struct DetailRouter: View {
    @ObservedObject var store: UsageStore
    var body: some View {
        switch store.page ?? .overview {
        case .overview: OverviewPage(store: store)
        case .quotaHistory: QuotaHistoryPage(store: store)
        case .projects: ProjectsPage(store: store)
        case .sessions: SessionsPage(store: store)
        case .models: ModelsPage(store: store)
        }
    }
}

// MARK: - Sidebar

struct SidebarView: View {
    @ObservedObject var store: UsageStore
    @Namespace private var pages
    @Namespace private var providers
    @Namespace private var machines
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var scheme
    private var ink: Color { scheme == .dark ? Color(white: 0.94) : Color(white: 0.12) }
    private var muted: Color { scheme == .dark ? Color(white: 0.72) : Color(white: 0.38) }

    var body: some View {
        let cxCount = store.snapshot?.codexSessionCount ?? 0
        let agCount = store.snapshot?.agySessionCount ?? 0
        let clCount = store.snapshot?.claudeSessionCount ?? 0
        let gmCount = store.snapshot?.geminiCLISessionCount ?? 0
        let devices = store.snapshot?.devices ?? []

        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(SidebarPage.allCases) { p in
                    let selected = (store.page ?? .overview) == p
                    Button {
                        store.page = p
                    } label: {
                        HStack(spacing: 9) {
                            Image(systemName: p.symbol)
                                .symbolVariant(selected ? .fill : .none)
                                .font(.system(size: 15, weight: .medium))
                                .frame(width: 20)
                                .foregroundStyle(Color.accentColor)
                            Text(p.title).font(.system(size: 13.5, weight: selected ? .semibold : .regular))
                            Spacer()
                        }
                        .padding(.horizontal, 11)
                        .frame(height: 34)
                    }
                    .buttonStyle(NavigationRowStyle())
                    .matchedGeometryEffect(id: p, in: pages)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
                filters(devices: devices, cxCount: cxCount, agCount: agCount, clCount: clCount, gmCount: gmCount)
            }
            .background {
                marker(store.page ?? .overview, in: pages)
                if store.page != .quotaHistory {
                    marker(store.providerFilter, in: providers)
                    if (devices.count > 1 && store.deviceFilter == "all") ||
                        devices.contains(where: { $0.deviceId == store.deviceFilter }) {
                        marker(store.deviceFilter, in: machines)
                    }
                }
            }
            .padding(12)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { sidebarFooter }
        .foregroundStyle(ink, muted)
        .background(scheme == .dark ? Color(white: 0.13).opacity(0.65) : Color(white: 0.96).opacity(0.54))
    }

    private func marker<ID: Hashable>(_ id: ID, in namespace: Namespace.ID) -> some View {
        RoundedRectangle(cornerRadius: 9, style: .continuous)
            .fill(Color.accentColor.opacity(0.16))
            .matchedGeometryEffect(id: id, in: namespace, isSource: false)
            .animation(reduced ? nil : MonitorMotion.select, value: id)
            .allowsHitTesting(false)
    }

    private func groupTitle(_ title: String) -> some View {
        Text(title).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(muted)
            .padding(.top, 19).padding(.bottom, 4).padding(.leading, 11)
    }

    @ViewBuilder
    private func filters(devices: [DeviceSummaryItem], cxCount: Int, agCount: Int, clCount: Int, gmCount: Int) -> some View {
        let showClaude = store.monitorClaudeCode && (clCount > 0 || (store.overview?.claudeSessionCount ?? 0) > 0 || store.providerFilter == .claude)
        let showGeminiCLI = store.monitorGeminiCLI && (gmCount > 0 || (store.overview?.geminiCLISessionCount ?? 0) > 0 || store.providerFilter == .geminiCLI)
        if store.page != .quotaHistory {
            groupTitle("来源")
            Group {
                sourceFilterRow(filter: .all, name: "全部来源", subName: nil, dotColor: nil, count: cxCount + agCount + clCount + gmCount)
                sourceFilterRow(filter: .codex, name: "Codex", subName: "OpenAI", dotColor: Palette.codex, count: cxCount)
                sourceFilterRow(filter: .antigravity, name: "Antigravity", subName: "Google", dotColor: Palette.agy, count: agCount)
                if showClaude {
                    sourceFilterRow(filter: .claude, name: "Claude Code", subName: "Anthropic", dotColor: Palette.claude, count: clCount)
                }
                if showGeminiCLI {
                    sourceFilterRow(filter: .geminiCLI, name: "Gemini CLI", subName: "Google", dotColor: Palette.geminiCLI, count: gmCount)
                }
            }
            if devices.count > 1 || store.deviceFilter != "all" {
                groupTitle("设备")
                Group {
                    let totalDevSessions = devices.reduce(0) { $0 + $1.sessionCount }
                    deviceFilterRow(
                        id: "all",
                        name: "全部设备",
                        symbol: "rectangle.stack",
                        freshnessColor: nil,
                        helpText: "汇总全部已连接设备",
                        count: totalDevSessions
                    )
                    ForEach(devices) { dev in
                        let isLinux = dev.platform.lowercased().contains("linux")
                        let sym = isLinux ? "terminal" : (dev.isLocal ? "laptopcomputer" : "desktopcomputer")
                        let freshColor: Color? = {
                            if dev.isLocal { return nil }
                            if dev.isStale() { return Color(nsColor: .systemOrange) }
                            return Date().timeIntervalSince(dev.lastSyncedAt) < 7200
                                ? Color(nsColor: .systemGreen)
                                : Color.secondary.opacity(0.5)
                        }()
                        let tip = dev.isLocal
                            ? "\(dev.deviceName) · 本机实时读取"
                            : "\(dev.deviceName) (\(dev.platform)) · 上次同步 \(Formatters.relative(dev.lastSyncedAt))"
                        deviceFilterRow(
                            id: dev.deviceId,
                            name: dev.deviceName,
                            symbol: sym,
                            freshnessColor: freshColor,
                            helpText: tip,
                            count: dev.sessionCount
                        )
                    }
                }
            }
        }
    }

    private var sidebarFooter: some View {
        let groups = store.quotaGroups
        return VStack(alignment: .leading, spacing: 8) {
            if let upd = store.availableUpdate {
                VStack(alignment: .leading, spacing: 6) {
                    Button {
                        store.installAvailableUpdate()
                    } label: {
                        HStack(spacing: 6) {
                            if store.isUpdatingApp {
                                ProgressView()
                                    .controlSize(.mini)
                                    .frame(width: 12, height: 12)
                            } else {
                                Image(systemName: store.updateStatusIsError ? "exclamationmark.triangle.fill" : "arrow.down.circle.fill")
                                    .font(.system(size: 12))
                                    .foregroundStyle(store.updateStatusIsError ? Color(nsColor: .systemRed) : Palette.action)
                            }
                            Text(store.isUpdatingApp
                                 ? "正在升级 v\(upd.version)…"
                                 : (store.updateStatusIsError ? "重试重启安装" : "v\(upd.version) 已就绪 · 重启安装"))
                                .font(.system(size: 11, weight: .semibold))
                                .lineLimit(1)
                            Spacer(minLength: 2)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(store.isUpdatingApp || store.isCheckingUpdate)

                    if (store.isUpdatingApp || store.updateStatusIsError) && !store.updateStatusText.isEmpty {
                        Text(store.updateStatusText)
                            .font(.system(size: 10))
                            .foregroundStyle(store.updateStatusIsError ? Color(nsColor: .systemRed) : .secondary)
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(store.updateStatusIsError ? Color(nsColor: .systemRed).opacity(0.09) : Palette.action.opacity(0.12))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(store.updateStatusIsError ? Color(nsColor: .systemRed).opacity(0.30) : Palette.action.opacity(0.25))
                )
            }

            if !groups.isEmpty {
                VStack(alignment: .leading, spacing: 9) {
                    Text("已用额度").font(.caption.weight(.medium)).foregroundStyle(muted)
                    ForEach(groups) { group in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Dot(color: group.pool.tint, size: 7)
                                Text(group.pool.name).font(.callout.weight(.semibold))
                                Spacer()
                                Text(group.rate.planType.uppercased()).font(.caption).foregroundStyle(muted)
                            }
                            ForEach(group.windows) { item in
                                Button {
                                    store.showQuota(group.pool, window: item.value)
                                } label: {
                                    if item.age() == .fresh {
                                        sidebarMicroWindowBar(window: item.value, qe: item.estimate, baseColor: group.pool.tint)
                                            .frame(height: 18)
                                            .accessibilityLabel("\(group.pool.name)，\(item.value.limitTitle)，已用 \(Formatters.percent(item.value.usedPercent))")
                                    } else {
                                        HStack {
                                            Text(item.value.shortWindowLabel)
                                            Spacer()
                                            Text(item.age() == .expired ? "上轮结束" : "上次已用 " + Formatters.percent(item.value.usedPercent))
                                        }
                                        .font(.caption).foregroundStyle(muted).frame(height: 18)
                                    }
                                }
                                .buttonStyle(NavigationRowStyle())
                                .help("查看\(group.pool.name)额度历史")
                            }
                        }
                    }
                }
                .padding(12)
                .background(ink.opacity(0.055), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            Rectangle().fill(ink.opacity(0.14)).frame(height: 0.5)
            Button {
                store.openSettingsFrontmost()
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: "gearshape")
                    Text("设置")
                    Spacer()
                    HStack(spacing: 3) {
                        ForEach(["⌘", "逗号"], id: \.self) { key in
                            Text(key).font(.system(size: 10.5, weight: .medium))
                                .padding(.horizontal, 4).frame(height: 17)
                                .foregroundStyle(muted)
                                .background(ink.opacity(0.065), in: RoundedRectangle(cornerRadius: 4))
                        }
                    }
                    .accessibilityHidden(true)
                }
                .padding(.horizontal, 11)
                .frame(height: 30)
            }
            .buttonStyle(NavigationRowStyle())
            .help("打开设置（Command + 逗号）")
        }
        .padding(12)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func sidebarMicroWindowBar(
        window w: RateLimitWindowInfo,
        qe: QuotaTokenEstimate?,
        baseColor: Color
    ) -> some View {
        let pct = w.effectiveUsedPercent()
        let tint = Palette.quota(pct, base: baseColor)
        return HStack(spacing: 6) {
            Text(w.shortWindowLabel)
                .font(.system(size: 10))
                .foregroundStyle(muted)
                .frame(width: 18, alignment: .leading)
            SplitQuotaBar(
                totalPercent: pct,
                localPercent: qe?.tokensPerPercent == nil ? nil : qe?.localUsedPercent,
                syncedPeersPercent: qe?.syncedPeersUsedPercent ?? 0,
                color: tint,
                height: 4
            )
            Text(Formatters.percent(pct, digits: 0))
                .font(.system(size: 10.5, weight: .semibold))
                .monospacedDigit()
                .rollingNumber(pct)
                .foregroundStyle(ink)
                .frame(width: 34, alignment: .trailing)
        }
    }

    private func deviceFilterRow(
        id: String,
        name: String,
        symbol: String,
        freshnessColor: Color?,
        helpText: String,
        count: Int
    ) -> some View {
        let isSelected = store.deviceFilter == id
        return Button {
            if id != "all" && store.deviceFilter == id {
                store.deviceFilter = "all"
            } else {
                store.deviceFilter = id
            }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: symbol)
                    .font(.system(size: 11))
                    .foregroundStyle(isSelected ? ink : muted)
                    .frame(width: 12)
                Text(name)
                    .fontWeight(isSelected ? .semibold : .regular)
                    .lineLimit(1)
                if let freshnessColor {
                    Dot(color: freshnessColor, size: 5.5)
                }
                Spacer(minLength: 4)
                Text("\(count)")
                    .monospacedDigit()
                    .foregroundStyle(isSelected ? ink : muted)
            }
            .font(.system(size: 12))
            .padding(.horizontal, 11)
            .frame(height: 30)
        }
        .buttonStyle(NavigationRowStyle())
        .matchedGeometryEffect(id: id, in: machines)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .help(helpText)
    }

    private func sourceFilterRow(filter: ProviderFilter, name: String, subName: String?, dotColor: Color?, count: Int) -> some View {
        let isSelected = store.providerFilter == filter
        return Button {
            if filter != .all && store.providerFilter == filter {
                store.providerFilter = .all
            } else {
                store.providerFilter = filter
            }
        } label: {
            HStack(spacing: 7) {
                if let dotColor {
                    Dot(color: dotColor)
                } else {
                    Image(systemName: "line.3.horizontal.decrease.circle")
                        .font(.system(size: 11))
                        .foregroundStyle(muted)
                        .frame(width: 8)
                }
                Text(name)
                    .fontWeight(isSelected ? .semibold : .regular)
                    .lineLimit(1)
                if let subName {
                    Text(subName)
                        .font(.system(size: 10.5))
                        .foregroundStyle(muted)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Text("\(count)")
                    .monospacedDigit()
                    .foregroundStyle(isSelected ? ink : muted)
            }
            .font(.system(size: 12))
            .padding(.horizontal, 11)
            .frame(height: 30)
        }
        .buttonStyle(NavigationRowStyle())
        .matchedGeometryEffect(id: filter, in: providers)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Overview

struct OverviewPage: View {
    @ObservedObject var store: UsageStore
    var body: some View {
        ScrollView {
            OverviewContent(store: store)
                .padding(22)
        }
        .background(Palette.canvas)
    }
}

struct OverviewContent: View {
    @ObservedObject var store: UsageStore

    private var snap: DashboardSnapshot { store.snapshot ?? .placeholder }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let snapshot = store.snapshot, snapshot.matchedSessions == 0 {
                emptyOverview
                CurrentQuotas(store: store)
            } else {
                CurrentQuotas(store: store)
                VStack(alignment: .leading, spacing: 17) {
                    metrics
                    Divider()
                    dailyCard
                }
                .card(padding: 20)
                HStack(alignment: .top, spacing: 16) {
                    sourceCard
                    if store.daysWindow == .d1 {
                        todayModelsCard
                    } else {
                        hourlyCard
                    }
                }
                .frame(height: 204)
                projectsCard
            }
        }
        .redacted(reason: store.snapshot == nil ? .placeholder : [])
    }

    private var emptyOverview: some View {
        let filtered = !store.search.isEmpty || store.providerFilter != .all || store.deviceFilter != "all" ||
            store.projectFilter != nil || store.branchFilter != nil || store.dayFilter != nil ||
            store.hourFilter != nil || store.modelFilter != nil
        return ContentUnavailableView {
            Label(filtered ? "没有匹配的会话" : "这段时间还没有用量", systemImage: filtered ? "magnifyingglass" : "chart.bar")
        } description: {
            Text(filtered ? "试试其他关键词，或清除筛选来查看全部来源。" : "可以切换时间范围，或在使用 Codex、Antigravity 后按 ⌘R 刷新。")
        } actions: {
            if filtered {
                Button("清除筛选") {
                    store.clearSessionDrillFilters()
                    store.search = ""
                    store.providerFilter = .all
                    store.deviceFilter = "all"
                }
            }
        }
        .frame(minHeight: 210)
        .card()
    }

    // MARK: Metrics

    private var metrics: some View {
        let s = snap.summary
        let today = store.daysWindow == .d1
        let secondaryTokens = today ? snap.last7Days.totalTokens / 7 : snap.today.totalTokens
        let peak = snap.hourly.max(by: { $0.total < $1.total })
        return HStack(spacing: 18) {
            UsageMetric(title: store.daysWindow.longLabel + "用量", symbol: "chart.bar.fill", color: Palette.action,
                        value: Formatters.tokens(s.totalTokens), number: Double(s.totalTokens),
                        caption: "\(Formatters.integer(s.calls)) 次调用 · \(Formatters.integer(snap.matchedSessions)) 个会话",
                        isPrimary: true)
                .frame(minWidth: 186)
                .help("\(Formatters.integer(Int(s.totalTokens))) Token")
            Divider().frame(height: 58)
            if today, let peak, peak.total > 0 {
                Button {
                    store.drillDownToTodayHour(peak.hour)
                } label: {
                    UsageMetric(title: "高峰时段", symbol: "clock.fill", color: .orange, value: peak.rangeLabel,
                                caption: "峰值 \(Formatters.tokens(peak.total))")
                }
                .buttonStyle(.plain)
                .help("查看这个时段的会话")
            } else {
                UsageMetric(title: today ? "近 7 天日均" : "今日用量", symbol: "sun.max.fill", color: .orange,
                            value: Formatters.tokens(secondaryTokens), number: Double(secondaryTokens),
                            caption: "近 7 天 \(Formatters.tokens(snap.last7Days.totalTokens))")
            }
            UsageMetric(title: "缓存命中率", symbol: "bolt.fill", color: .green,
                        value: Formatters.percent(s.cacheHitRate), number: s.cacheHitRate,
                        caption: "预计净省 ≈\(Formatters.usd(s.cacheSavingsUSD))（非账单）")
            UsageMetric(title: CostEstimateCopy.title, symbol: "dollarsign.circle.fill", color: Palette.partner,
                        value: "≈" + Formatters.usd(s.estCostUSD), number: s.estCostUSD,
                        caption: today ? "非实际账单 · 近 7 天 ≈\(Formatters.usd(snap.last7Days.estCostUSD))" : CostEstimateCopy.shortCaption,
                        trailingAccessory: AnyView(CostEstimateInfoButton()))
                .help(CostEstimateCopy.tooltip)
        }
    }

    // MARK: Trend Chart (24-Hour Intraday when `今日`, Adaptive Daily Bars otherwise)

    private struct Seg: Identifiable {
        let id: String
        let date: Date
        let series: String
        let value: Double
    }

    private struct HourSeg: Identifiable {
        let id: String
        let hourKey: String
        let hour: Int
        let series: String
        let value: Double
    }

    private var hasClaudeSeries: Bool {
        snap.claudeBucket.totalTokens > 0 || snap.claudeSessionCount > 0 || store.providerFilter == .claude
    }

    private var hasGeminiCLISeries: Bool {
        snap.geminiCLIBucket.totalTokens > 0 || snap.geminiCLISessionCount > 0 || store.providerFilter == .geminiCLI
    }

    private var activeProviderScale: (domain: [String], range: [Color]) {
        var dom = ["Codex", "Antigravity"]
        var rng = [Palette.codex, Palette.agy]
        if hasClaudeSeries {
            dom.append("Claude Code")
            rng.append(Palette.claude)
        }
        if hasGeminiCLISeries {
            dom.append("Gemini CLI")
            rng.append(Palette.geminiCLI)
        }
        return (dom, rng)
    }

    private var chartScaleConfig: (domain: [String], range: [Color]) {
        switch store.chartMode {
        case .provider: return activeProviderScale
        case .tokenType: return (Palette.typeDomain, Palette.typeRange)
        case .nonCached: return (Palette.nonCachedDomain, Palette.nonCachedRange)
        }
    }

    private var segments: [Seg] {
        let incClaude = hasClaudeSeries
        let incGemCLI = hasGeminiCLISeries
        return snap.dailySeries.flatMap { d -> [Seg] in
            switch store.chartMode {
            case .provider:
                var rows = [
                    Seg(id: d.dateString + "c", date: d.date, series: "Codex", value: Double(d.codexTokens)),
                    Seg(id: d.dateString + "a", date: d.date, series: "Antigravity", value: Double(d.agyTokens))
                ]
                if incClaude {
                    rows.append(Seg(id: d.dateString + "cl", date: d.date, series: "Claude Code", value: Double(d.claudeTokens)))
                }
                if incGemCLI {
                    rows.append(Seg(id: d.dateString + "gm", date: d.date, series: "Gemini CLI", value: Double(d.geminiCLITokens)))
                }
                return rows
            case .tokenType:
                return [
                    Seg(id: d.dateString + "r", date: d.date, series: "缓存读取", value: Double(d.bucket.cacheRead + d.bucket.cacheWrite)),
                    Seg(id: d.dateString + "i", date: d.date, series: "新增输入", value: Double(d.bucket.uncachedInput)),
                    Seg(id: d.dateString + "o", date: d.date, series: "输出", value: Double(d.bucket.output))
                ]
            case .nonCached:
                return [
                    Seg(id: d.dateString + "i", date: d.date, series: "新增输入", value: Double(d.bucket.uncachedInput)),
                    Seg(id: d.dateString + "o", date: d.date, series: "输出", value: Double(d.bucket.output))
                ]
            }
        }
    }

    private var hourSegments: [HourSeg] {
        let incClaude = hasClaudeSeries
        let incGemCLI = hasGeminiCLISeries
        return snap.hourly.flatMap { h -> [HourSeg] in
            let k = String(h.hour)
            switch store.chartMode {
            case .provider:
                var rows = [
                    HourSeg(id: k + "c", hourKey: k, hour: h.hour, series: "Codex", value: Double(h.codexTokens)),
                    HourSeg(id: k + "a", hourKey: k, hour: h.hour, series: "Antigravity", value: Double(h.agyTokens))
                ]
                if incClaude {
                    rows.append(HourSeg(id: k + "cl", hourKey: k, hour: h.hour, series: "Claude Code", value: Double(h.claudeTokens)))
                }
                if incGemCLI {
                    rows.append(HourSeg(id: k + "gm", hourKey: k, hour: h.hour, series: "Gemini CLI", value: Double(h.geminiCLITokens)))
                }
                return rows
            case .tokenType:
                return [
                    HourSeg(id: k + "r", hourKey: k, hour: h.hour, series: "缓存读取", value: Double(h.bucket.cacheRead + h.bucket.cacheWrite)),
                    HourSeg(id: k + "i", hourKey: k, hour: h.hour, series: "新增输入", value: Double(h.bucket.uncachedInput)),
                    HourSeg(id: k + "o", hourKey: k, hour: h.hour, series: "输出", value: Double(h.bucket.output))
                ]
            case .nonCached:
                return [
                    HourSeg(id: k + "i", hourKey: k, hour: h.hour, series: "新增输入", value: Double(h.bucket.uncachedInput)),
                    HourSeg(id: k + "o", hourKey: k, hour: h.hour, series: "输出", value: Double(h.bucket.output))
                ]
            }
        }
    }

    /// Header pill stays rock-solid via sticky non-empty hover latch OR explicit click-to-pin!
    private var headerDayPoint: DailyPoint? {
        guard let target = store.pinnedDay ?? store.latchedDay else { return nil }
        return snap.dailySeries.first { Formatters.calendarUTC8.isDate($0.date, inSameDayAs: target) }
    }

    private var tooltipDayPoint: DailyPoint? {
        if let pinned = store.pinnedDay {
            if let hov = store.hoveredDay,
               let hovPt = snap.dailySeries.first(where: { Formatters.calendarUTC8.isDate($0.date, inSameDayAs: hov) }),
               hovPt.bucket.calls > 0 {
                return hovPt
            }
            return snap.dailySeries.first { Formatters.calendarUTC8.isDate($0.date, inSameDayAs: pinned) }
        }
        guard let lat = store.latchedDay else { return nil }
        return snap.dailySeries.first { Formatters.calendarUTC8.isDate($0.date, inSameDayAs: lat) }
    }

    private var headerHourBin: HourBin? {
        guard let hr = store.pinnedHour ?? store.latchedHour, (0..<snap.hourly.count).contains(hr) else { return nil }
        return snap.hourly[hr]
    }

    private var tooltipHourBin: HourBin? {
        if let pinned = store.pinnedHour, (0..<snap.hourly.count).contains(pinned) {
            if let hov = store.hoveredHour, (0..<snap.hourly.count).contains(hov), snap.hourly[hov].bucket.calls > 0 {
                return snap.hourly[hov]
            }
            return snap.hourly[pinned]
        }
        guard let lat = store.latchedHour, (0..<snap.hourly.count).contains(lat) else { return nil }
        return snap.hourly[lat]
    }

    private var adaptiveDailyBarWidth: MarkDimension {
        let n = snap.dailySeries.count
        if n <= 10 { return .fixed(36) }
        if n <= 20 { return .fixed(24) }
        return .ratio(0.66)
    }

    private func resolveHoveredHour(at location: CGPoint, proxy: ChartProxy, geo: GeometryProxy) -> Int? {
        guard let plotFrame = proxy.plotFrame else { return nil }
        let rect = geo[plotFrame]
        guard rect.width > 0, rect.contains(location) else { return nil }
        let plotX = location.x - rect.minX
        if let str: String = proxy.value(atX: plotX), let h = Int(str), (0..<24).contains(h) {
            return h
        }
        let idx = Int(floor((plotX / rect.width) * 24.0))
        return max(0, min(23, idx))
    }

    private func resolveHoveredDay(at location: CGPoint, proxy: ChartProxy, geo: GeometryProxy) -> Date? {
        guard let plotFrame = proxy.plotFrame, !snap.dailySeries.isEmpty else { return nil }
        let rect = geo[plotFrame]
        guard rect.width > 0, rect.contains(location) else { return nil }
        let plotX = location.x - rect.minX
        if let rawDate: Date = proxy.value(atX: plotX) {
            let dayStart = Formatters.calendarUTC8.startOfDay(for: rawDate)
            if let hit = snap.dailySeries.first(where: { Formatters.calendarUTC8.isDate($0.date, inSameDayAs: dayStart) }) {
                return hit.date
            }
        }
        let idx = max(0, min(snap.dailySeries.count - 1, Int(floor((plotX / rect.width) * CGFloat(snap.dailySeries.count)))))
        return snap.dailySeries[idx].date
    }

    private var dailyCard: some View {
        let isTodayMode = (store.daysWindow == .d1)
        let cfg = chartScaleConfig
        return VStack(alignment: .leading, spacing: 14) {
            CardHeader(title: isTodayMode ? "分时用量" : "每日用量") {
                HStack(spacing: 12) {
                    if isTodayMode, let hb = headerHourBin, (store.pinnedHour != nil || hb.total > 0) {
                        let isPinned = (store.pinnedHour == hb.hour)
                        HStack(spacing: 6) {
                            if isPinned {
                                Image(systemName: "pin.fill")
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(Palette.action)
                            }
                            Text("\(hb.rangeLabel) · \(Formatters.tokens(hb.total))")
                                .font(.system(size: 11.5, weight: .medium))
                                .monospacedDigit()
                            if hb.bucket.calls > 0 {
                                Button("查看会话 →") {
                                    store.drillDownToTodayHour(hb.hour)
                                }
                                .buttonStyle(.link)
                                .font(.system(size: 11.5, weight: .semibold))
                            }
                            Button {
                                store.pinnedHour = nil
                                store.latchedHour = nil
                                store.hoveredHour = nil
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help(isPinned ? "取消固定" : "清除选中")
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3.5)
                        .background(Capsule().fill(isPinned ? Palette.action.opacity(0.12) : Color.primary.opacity(0.06)))
                        .overlay(Capsule().strokeBorder(isPinned ? Palette.action.opacity(0.28) : Color.clear))
                    } else if !isTodayMode, let p = headerDayPoint, (store.pinnedDay != nil || p.bucket.totalTokens > 0) {
                        let isPinned = store.pinnedDay.map { Formatters.calendarUTC8.isDate($0, inSameDayAs: p.date) } ?? false
                        HStack(spacing: 6) {
                            if isPinned {
                                Image(systemName: "pin.fill")
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(Palette.action)
                            }
                            Text("\(Formatters.monthDay.string(from: p.date)) · \(Formatters.tokens(p.bucket.totalTokens))")
                                .font(.system(size: 11.5, weight: .medium))
                                .monospacedDigit()
                            if p.bucket.calls > 0 {
                                Button("查看会话 →") {
                                    store.drillDownToDay(p.date)
                                }
                                .buttonStyle(.link)
                                .font(.system(size: 11.5, weight: .semibold))
                            }
                            Button {
                                store.pinnedDay = nil
                                store.latchedDay = nil
                                store.hoveredDay = nil
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help(isPinned ? "取消固定" : "清除选中")
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3.5)
                        .background(Capsule().fill(isPinned ? Palette.action.opacity(0.12) : Color.primary.opacity(0.06)))
                        .overlay(Capsule().strokeBorder(isPinned ? Palette.action.opacity(0.28) : Color.clear))
                    } else {
                        ForEach(Array(zip(cfg.domain, cfg.range)), id: \.0) { name, color in
                            LegendItem(title: name, color: color)
                        }
                    }

                    SlidingPicker(title: "图表分组", selection: $store.chartMode,
                                  options: ChartStackMode.allCases, compact: true) { $0.label }
                }
            }

            if isTodayMode {
                let activeTip = tooltipHourBin
                Chart {
                    ForEach(hourSegments) { hs in
                        let isHighlighted = (activeTip?.hour == hs.hour) || (store.pinnedHour == hs.hour)
                        BarMark(
                            x: .value("小时", hs.hourKey),
                            y: .value("Token", hs.value),
                            width: .ratio(0.64)
                        )
                        .foregroundStyle(by: .value("系列", hs.series))
                        .accessibilityLabel("\(hs.hour) 时，\(hs.series)")
                        .accessibilityValue("\(Int(hs.value)) Token")
                        .opacity((store.pinnedHour != nil && !isHighlighted) ? 0.52 : 1.0)
                        .cornerRadius(2.5)
                    }
                    if let hb = activeTip, hb.total > 0 || store.pinnedHour == hb.hour {
                        RuleMark(x: .value("小时", String(hb.hour)))
                            .foregroundStyle(Palette.action.opacity(0.32))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 2]))
                    }
                }
                .chartForegroundStyleScale(domain: cfg.domain, range: cfg.range)
                .chartLegend(.hidden)
                .chartOverlay { proxy in
                    GeometryReader { geo in
                        ZStack(alignment: .topLeading) {
                            Rectangle()
                                .fill(Color.clear)
                                .contentShape(Rectangle())
                                .onContinuousHover { phase in
                                    switch phase {
                                    case .active(let loc):
                                        let h = resolveHoveredHour(at: loc, proxy: proxy, geo: geo)
                                        store.updateChartHoverHour(h, location: loc)
                                    case .ended:
                                        store.onChartPlotHoverEnded()
                                    }
                                }
                                .gesture(
                                    SpatialTapGesture().onEnded { val in
                                        guard let h = resolveHoveredHour(at: val.location, proxy: proxy, geo: geo) else {
                                            store.pinnedHour = nil
                                            store.latchedHour = nil
                                            return
                                        }
                                        let bin = snap.hourly[h]
                                        if store.pinnedHour == h && bin.bucket.calls > 0 {
                                            store.drillDownToTodayHour(h)
                                        } else if bin.bucket.calls > 0 {
                                            store.pinnedHour = h
                                            store.latchedHour = h
                                        } else {
                                            store.pinnedHour = nil
                                            store.latchedHour = nil
                                        }
                                    }
                                )

                            if let hb = activeTip,
                               (hb.total > 0 || store.pinnedHour == hb.hour),
                               let pf = proxy.plotFrame {
                                let rect = geo[pf]
                                let tipW: CGFloat = 186
                                let relX = proxy.position(forX: String(hb.hour)) ?? (((CGFloat(hb.hour) + 0.5) / 24.0) * rect.width)
                                let barCenterX = rect.minX + relX
                                let gap: CGFloat = 18
                                let rawX = (barCenterX <= rect.midX) ? (barCenterX + gap) : (barCenterX - gap - tipW)
                                let clampedX = max(rect.minX + 4, min(rect.maxX - tipW - 4, rawX))
                                let clampedY = max(4, rect.minY + 4)

                                HourTooltip(
                                    bin: hb,
                                    isPinned: store.pinnedHour == hb.hour,
                                    onDrillDown: hb.bucket.calls > 0 ? { store.drillDownToTodayHour(hb.hour) } : nil
                                )
                                .frame(width: tipW)
                                .onHover { inside in
                                    store.isHoveringChartTooltip = inside
                                }
                                .padding(.leading, clampedX)
                                .padding(.top, clampedY)
                            }
                        }
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                            .foregroundStyle(Color.primary.opacity(0.12))
                        AxisValueLabel {
                            if let v = value.as(Double.self) {
                                Text(Formatters.compactTokens(Int64(v)))
                                    .font(.system(size: 10))
                                    .monospacedDigit()
                            }
                        }
                    }
                }
                .chartXAxis {
                    AxisMarks { value in
                        AxisValueLabel {
                            let h = value.as(String.self) ?? ""
                            Text(["0", "3", "6", "9", "12", "15", "18", "21"].contains(h) ? "\(h):00" : "")
                                .font(.system(size: 10))
                                .monospacedDigit()
                        }
                    }
                }
                .frame(height: 186)
            } else {
                let barW = adaptiveDailyBarWidth
                let activeDayTip = tooltipDayPoint
                Chart {
                    ForEach(segments) { s in
                        let isSelectedOrHovered = (store.pinnedDay.map { Formatters.calendarUTC8.isDate($0, inSameDayAs: s.date) } ?? false)
                            || (activeDayTip.map { Formatters.calendarUTC8.isDate($0.date, inSameDayAs: s.date) } ?? false)
                        BarMark(
                            x: .value("日期", s.date, unit: .day),
                            y: .value("Token", s.value),
                            width: barW
                        )
                        .foregroundStyle(by: .value("系列", s.series))
                        .accessibilityLabel("\(Formatters.monthDay.string(from: s.date))，\(s.series)")
                        .accessibilityValue("\(Int(s.value)) Token")
                        .opacity((store.pinnedDay != nil && !isSelectedOrHovered) ? 0.52 : 1.0)
                        .cornerRadius(2.5)
                    }
                    if let p = activeDayTip, p.bucket.totalTokens > 0 || (store.pinnedDay.map { Formatters.calendarUTC8.isDate($0, inSameDayAs: p.date) } ?? false) {
                        RuleMark(x: .value("日期", p.date, unit: .day))
                            .foregroundStyle(Palette.action.opacity(0.32))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 2]))
                    }
                }
                .chartForegroundStyleScale(domain: cfg.domain, range: cfg.range)
                .chartLegend(.hidden)
                .chartOverlay { proxy in
                    GeometryReader { geo in
                        ZStack(alignment: .topLeading) {
                            Rectangle()
                                .fill(Color.clear)
                                .contentShape(Rectangle())
                                .onContinuousHover { phase in
                                    switch phase {
                                    case .active(let loc):
                                        let d = resolveHoveredDay(at: loc, proxy: proxy, geo: geo)
                                        store.updateChartHoverDay(d, location: loc)
                                    case .ended:
                                        store.onChartPlotHoverEnded()
                                    }
                                }
                                .gesture(
                                    SpatialTapGesture().onEnded { val in
                                        guard let d = resolveHoveredDay(at: val.location, proxy: proxy, geo: geo),
                                              let pt = snap.dailySeries.first(where: { Formatters.calendarUTC8.isDate($0.date, inSameDayAs: d) }) else {
                                            store.pinnedDay = nil
                                            store.latchedDay = nil
                                            return
                                        }
                                        let alreadyPinned = store.pinnedDay.map { Formatters.calendarUTC8.isDate($0, inSameDayAs: d) } ?? false
                                        if alreadyPinned && pt.bucket.calls > 0 {
                                            store.drillDownToDay(d)
                                        } else if pt.bucket.calls > 0 {
                                            store.pinnedDay = pt.date
                                            store.latchedDay = pt.date
                                        } else {
                                            store.pinnedDay = nil
                                            store.latchedDay = nil
                                        }
                                    }
                                )

                            if let p = activeDayTip,
                               (p.bucket.totalTokens > 0 || (store.pinnedDay.map { Formatters.calendarUTC8.isDate($0, inSameDayAs: p.date) } ?? false)),
                               let pf = proxy.plotFrame {
                                let rect = geo[pf]
                                let tipW: CGFloat = 186
                                let pIdx = snap.dailySeries.firstIndex(where: { $0.id == p.id }) ?? 0
                                let totalCount = max(1, snap.dailySeries.count)
                                let fallbackRelX = ((CGFloat(pIdx) + 0.5) / CGFloat(totalCount)) * rect.width
                                let relX = proxy.position(forX: p.date.addingTimeInterval(43200)) ?? fallbackRelX
                                let barCenterX = rect.minX + relX
                                let gap: CGFloat = 18
                                let rawX = (barCenterX <= rect.midX) ? (barCenterX + gap) : (barCenterX - gap - tipW)
                                let clampedX = max(rect.minX + 4, min(rect.maxX - tipW - 4, rawX))
                                let clampedY = max(4, rect.minY + 4)
                                let isPinned = store.pinnedDay.map { Formatters.calendarUTC8.isDate($0, inSameDayAs: p.date) } ?? false

                                DayTooltip(
                                    point: p,
                                    isPinned: isPinned,
                                    onDrillDown: p.bucket.calls > 0 ? { store.drillDownToDay(p.date) } : nil
                                )
                                .frame(width: tipW)
                                .onHover { inside in
                                    store.isHoveringChartTooltip = inside
                                }
                                .padding(.leading, clampedX)
                                .padding(.top, clampedY)
                            }
                        }
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                            .foregroundStyle(Color.primary.opacity(0.12))
                        AxisValueLabel {
                            if let v = value.as(Double.self) {
                                Text(Formatters.compactTokens(Int64(v)))
                                    .font(.system(size: 10))
                                    .monospacedDigit()
                            }
                        }
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 8)) { value in
                        AxisValueLabel {
                            if let d = value.as(Date.self) {
                                Text(Formatters.monthDayShort.string(from: d))
                                    .font(.system(size: 10))
                            }
                        }
                    }
                }
                .frame(height: 186)
            }
        }
        .onHover { inside in
            if !inside {
                store.clearUnpinnedChartHover()
            }
        }
        .help("单击固定用量，再次单击查看会话。时间按 UTC+8 显示。")
    }

    private var sourceCard: some View {
        if store.providerFilter != .all {
            let companyName: String = {
                switch store.providerFilter {
                case .codex: return "OpenAI"
                case .antigravity: return "Antigravity"
                case .claude: return "Claude Code"
                case .geminiCLI: return "Gemini CLI"
                case .all: return "全部"
                }
            }()
            let topMods = Array(snap.models.prefix(3))
            let restTok = snap.models.dropFirst(3).reduce(Int64(0)) { $0 + $1.totalTokens }
            var items: [(name: String, tokens: Int64, color: Color, drillModel: String?)] = topMods.enumerated().map { idx, m in
                (m.model, m.totalTokens, Palette.modelPalette[idx % Palette.modelPalette.count], m.model)
            }
            if restTok > 0 {
                items.append(("其他模型", restTok, Color.secondary.opacity(0.45), nil))
            }
            let total = max(1, items.reduce(Int64(0)) { $0 + $1.tokens })

            return AnyView(
                VStack(alignment: .leading, spacing: 12) {
                    CardHeader(title: "\(companyName) 模型占比") {
                        Button("全部模型") { store.page = .models }
                            .buttonStyle(.link)
                            .font(.system(size: 11.5))
                    }
                    if items.isEmpty {
                        Spacer()
                        Text("当前范围内暂无模型记录")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        Spacer()
                    } else {
                        HStack(spacing: 18) {
                            Chart {
                                ForEach(items, id: \.name) { item in
                                    SectorMark(angle: .value("Token", Double(item.tokens)), innerRadius: .ratio(0.66), angularInset: 1.5)
                                        .cornerRadius(3)
                                        .foregroundStyle(item.color)
                                }
                            }
                            .frame(width: 92, height: 92)

                            VStack(alignment: .leading, spacing: 7) {
                                ForEach(items, id: \.name) { item in
                                    Button {
                                        if let dm = item.drillModel { store.drillDownToModel(dm) }
                                    } label: {
                                        HStack(spacing: 6) {
                                            Dot(color: item.color, size: 6.5)
                                            Text(item.name)
                                                .font(.system(size: 11.5))
                                                .lineLimit(1)
                                            Spacer(minLength: 4)
                                            Text("\(Formatters.tokens(item.tokens)) · \(Formatters.percent(Double(item.tokens) / Double(total) * 100, digits: 0))")
                                                .font(.system(size: 11))
                                                .monospacedDigit()
                                                .foregroundStyle(.secondary)
                                        }
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                    Spacer(minLength: 0)
                    Text("共 \(snap.models.count) 个模型 · 点击模型名可查看关联会话")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .frame(maxHeight: .infinity, alignment: .top)
                .card()
            )
        }

        let cx = snap.codexBucket.totalTokens
        let ag = snap.agyBucket.totalTokens
        let cl = snap.claudeBucket.totalTokens
        let gm = snap.geminiCLIBucket.totalTokens
        let total = max(1, cx + ag + cl + gm)
        var items: [(String, Int64, Color, ProviderFilter, Int)] = [
            ("OpenAI · Codex", cx, Palette.codex, .codex, snap.codexSessionCount),
            ("Google · Antigravity", ag, Palette.agy, .antigravity, snap.agySessionCount)
        ]
        if hasClaudeSeries {
            items.append(("Anthropic · Claude Code", cl, Palette.claude, .claude, snap.claudeSessionCount))
        }
        if hasGeminiCLISeries {
            items.append(("Google · Gemini CLI", gm, Palette.geminiCLI, .geminiCLI, snap.geminiCLISessionCount))
        }
        let compactRows = items.count > 2
        let sessionSummary = items.map { item -> String in
            let short = item.3.label
            return "\(short) \(item.4)"
        }.joined(separator: " · ") + " 个会话"

        return AnyView(
            VStack(alignment: .leading, spacing: compactRows ? 10 : 14) {
                CardHeader(title: "来源占比")
                HStack(spacing: 18) {
                    Chart {
                        ForEach(items, id: \.0) { item in
                            SectorMark(angle: .value("Token", Double(max(0, item.1))), innerRadius: .ratio(0.66), angularInset: 1.5)
                                .cornerRadius(3)
                                .foregroundStyle(item.2)
                        }
                    }
                    .frame(width: 92, height: 92)

                    VStack(alignment: .leading, spacing: compactRows ? 6 : 10) {
                        ForEach(items, id: \.0) { item in
                            Button {
                                store.providerFilter = item.3
                            } label: {
                                if compactRows {
                                    HStack(spacing: 6) {
                                        Dot(color: item.2, size: 6.5)
                                        Text(item.0)
                                            .font(.system(size: 11.5))
                                            .lineLimit(1)
                                        Spacer(minLength: 4)
                                        Text("\(Formatters.tokens(item.1)) · \(Formatters.percent(Double(item.1) / Double(total) * 100, digits: 0))")
                                            .font(.system(size: 11))
                                            .monospacedDigit()
                                            .foregroundStyle(.secondary)
                                    }
                                    .contentShape(Rectangle())
                                } else {
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Dot(color: item.2, size: 7)
                                            Text(item.0).font(.system(size: 12))
                                        }
                                        Text("\(Formatters.tokens(item.1)) · \(Formatters.percent(Double(item.1) / Double(total) * 100))")
                                            .font(.system(size: 11))
                                            .monospacedDigit()
                                            .foregroundStyle(.secondary)
                                    }
                                    .contentShape(Rectangle())
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                Spacer(minLength: 0)
                Text(sessionSummary)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .card()
        )
    }

    private var todayModelsCard: some View {
        let top = Array(snap.models.prefix(4))
        let maxTok = Double(max(1, top.first?.totalTokens ?? 1))
        return VStack(alignment: .leading, spacing: 12) {
            CardHeader(title: "今日模型构成", subtitle: "点击模型可直接下钻查看今日会话") {
                Button("全部模型") { store.page = .models }
                    .buttonStyle(.link)
                    .font(.system(size: 11.5))
            }
            if top.isEmpty {
                Spacer()
                Text("今日暂无模型调用记录")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Spacer()
            } else {
                VStack(spacing: 9) {
                    ForEach(top) { m in
                        Button {
                            store.drillDownToModel(m.model)
                        } label: {
                            HStack(spacing: 10) {
                                Dot(color: Palette.provider(m.provider), size: 6.5)
                                Text(m.model)
                                    .font(.system(size: 12))
                                    .lineLimit(1)
                                Spacer(minLength: 6)
                                InlineBar(ratio: Double(m.totalTokens) / maxTok, color: Palette.provider(m.provider).opacity(0.85), height: 4.5)
                                    .frame(width: 84)
                                Text(Formatters.tokens(m.totalTokens))
                                    .font(.system(size: 12, weight: .medium))
                                    .monospacedDigit()
                                    .frame(width: 52, alignment: .trailing)
                                Text("≈" + Formatters.usd(m.cost))
                                    .font(.system(size: 11))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .frame(width: 56, alignment: .trailing)
                                    .help(CostEstimateCopy.tooltip)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .card()
    }

    private var hourlyCard: some View {
        let peak = snap.hourly.max(by: { $0.total < $1.total })
        let peakText = (peak?.total ?? 0) > 0 ? "高峰 \(peak!.hour):00–\(peak!.hour + 1):00" : "暂无数据"
        let incClaude = hasClaudeSeries
        let incGemCLI = hasGeminiCLISeries
        let scale = activeProviderScale
        return VStack(alignment: .leading, spacing: 14) {
            CardHeader(title: "活跃时段", subtitle: peakText)
            Chart {
                ForEach(snap.hourly) { h in
                    BarMark(x: .value("时", String(h.hour)), y: .value("Token", Double(h.codexTokens)), width: .ratio(0.72))
                        .foregroundStyle(by: .value("来源", "Codex"))
                        .cornerRadius(1.5)
                    BarMark(x: .value("时", String(h.hour)), y: .value("Token", Double(h.agyTokens)), width: .ratio(0.72))
                        .foregroundStyle(by: .value("来源", "Antigravity"))
                        .cornerRadius(1.5)
                    if incClaude {
                        BarMark(x: .value("时", String(h.hour)), y: .value("Token", Double(h.claudeTokens)), width: .ratio(0.72))
                            .foregroundStyle(by: .value("来源", "Claude Code"))
                            .cornerRadius(1.5)
                    }
                    if incGemCLI {
                        BarMark(x: .value("时", String(h.hour)), y: .value("Token", Double(h.geminiCLITokens)), width: .ratio(0.72))
                            .foregroundStyle(by: .value("来源", "Gemini CLI"))
                            .cornerRadius(1.5)
                    }
                }
            }
            .chartForegroundStyleScale(domain: scale.domain, range: scale.range)
            .chartLegend(.hidden)
            .chartYAxis(.hidden)
            .chartXAxis {
                AxisMarks { value in
                    AxisValueLabel {
                        let h = value.as(String.self) ?? ""
                        Text(["0", "6", "12", "18"].contains(h) ? "\(h)时" : "")
                            .font(.system(size: 10))
                    }
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .card()
    }

    // MARK: Projects

    private var projectsCard: some View {
        let top = Array(snap.projects.prefix(6))
        let maxTok = Double(max(1, top.first?.totalTokens ?? 1))
        return VStack(alignment: .leading, spacing: 12) {
            CardHeader(title: "活跃项目") {
                Button("查看全部") { store.page = .projects }
                    .buttonStyle(.link)
                    .font(.system(size: 12))
            }
            VStack(spacing: 0) {
                ForEach(Array(top.enumerated()), id: \.element.id) { idx, p in
                    Button {
                        store.drillDownToProject(p.project)
                    } label: {
                        HStack(spacing: 16) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(p.project)
                                    .font(.system(size: 13))
                                    .lineLimit(1)
                                Text(p.projectPath.isEmpty ? "—" : p.projectPath)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            ProviderDots(providers: p.providers)
                                .frame(width: 40, alignment: .trailing)

                            InlineBar(ratio: Double(p.totalTokens) / maxTok, color: Palette.provider(p.dominantProvider).opacity(0.85), height: 5)
                                .frame(width: 170)

                            Text(Formatters.tokens(p.totalTokens))
                                .font(.system(size: 13, weight: .medium))
                                .monospacedDigit()
                                .frame(width: 62, alignment: .trailing)

                            Text(Formatters.percent(p.hitRate))
                                .font(.system(size: 12))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .frame(width: 50, alignment: .trailing)

                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, 9)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if idx < top.count - 1 {
                        Divider()
                    }
                }
            }
        }
        .card(padding: 18)
    }

}

struct HourTooltip: View {
    let bin: HourBin
    var isPinned: Bool = false
    var onDrillDown: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Text("今日 \(bin.rangeLabel)")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer(minLength: 4)
                if isPinned {
                    HStack(spacing: 2.5) {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 8.5))
                        Text("已锁定")
                            .font(.system(size: 9.5, weight: .medium))
                    }
                    .foregroundStyle(Palette.action)
                }
            }
            Text(Formatters.tokens(bin.total))
                .font(.system(size: 16, weight: .semibold, design: .rounded))
                .monospacedDigit()
            row("OpenAI", Palette.codex, bin.codexTokens)
            row("Antigravity", Palette.agy, bin.agyTokens)
            if bin.claudeTokens > 0 {
                row("Claude Code", Palette.claude, bin.claudeTokens)
            }
            if bin.geminiCLITokens > 0 {
                row("Gemini CLI", Palette.geminiCLI, bin.geminiCLITokens)
            }

            if let onDrillDown, bin.bucket.calls > 0 {
                Divider().opacity(0.6)
                HStack(spacing: 6) {
                    Text("\(bin.bucket.calls) 次 · 估算 ≈\(Formatters.usd(bin.bucket.estCostUSD))")
                        .font(.system(size: 10.5))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .help(CostEstimateCopy.tooltip)
                    Spacer(minLength: 4)
                    Button("查看会话 →") {
                        onDrillDown()
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 11, weight: .semibold))
                }
            } else {
                Text(bin.bucket.calls > 0 ? "\(bin.bucket.calls) 次 · 估算 ≈\(Formatters.usd(bin.bucket.estCostUSD))（非账单）" : "该时段无调用")
                    .font(.system(size: 10.5))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.regularMaterial))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(isPinned ? Palette.action.opacity(0.35) : Color.primary.opacity(0.10)))
        .shadow(color: .black.opacity(0.14), radius: 8, y: 3)
    }

    private func row(_ name: String, _ color: Color, _ v: Int64) -> some View {
        HStack(spacing: 6) {
            Dot(color: color, size: 6)
            Text(name).font(.system(size: 11))
            Spacer(minLength: 12)
            Text(Formatters.tokens(v)).font(.system(size: 11, weight: .medium)).monospacedDigit()
        }
    }
}

struct DayTooltip: View {
    let point: DailyPoint
    var isPinned: Bool = false
    var onDrillDown: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(Formatters.monthDay.string(from: point.date))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                if isPinned {
                    HStack(spacing: 2.5) {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 8.5))
                        Text("已锁定")
                            .font(.system(size: 9.5, weight: .medium))
                    }
                    .foregroundStyle(Palette.action)
                }
            }
            Text(Formatters.tokens(point.bucket.totalTokens))
                .font(.system(size: 16, weight: .semibold, design: .rounded))
                .monospacedDigit()
            row("OpenAI", Palette.codex, point.codexTokens)
            row("Antigravity", Palette.agy, point.agyTokens)
            if point.claudeTokens > 0 {
                row("Claude Code", Palette.claude, point.claudeTokens)
            }
            if point.geminiCLITokens > 0 {
                row("Gemini CLI", Palette.geminiCLI, point.geminiCLITokens)
            }

            if let onDrillDown, point.bucket.calls > 0 {
                Divider().opacity(0.6)
                HStack(spacing: 6) {
                    Text("\(point.bucket.calls) 次 · 估算 ≈\(Formatters.usd(point.bucket.estCostUSD))")
                        .font(.system(size: 10.5))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .help(CostEstimateCopy.tooltip)
                    Spacer(minLength: 4)
                    Button("查看会话 →") {
                        onDrillDown()
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 11, weight: .semibold))
                }
            } else {
                Text(point.bucket.calls > 0 ? "\(point.bucket.calls) 次 · 估算 ≈\(Formatters.usd(point.bucket.estCostUSD))（非账单）" : "当日无调用")
                    .font(.system(size: 10.5))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.regularMaterial))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(isPinned ? Palette.action.opacity(0.35) : Color.primary.opacity(0.10)))
        .shadow(color: .black.opacity(0.14), radius: 8, y: 3)
    }

    private func row(_ name: String, _ color: Color, _ v: Int64) -> some View {
        HStack(spacing: 6) {
            Dot(color: color, size: 6)
            Text(name).font(.system(size: 11))
            Spacer(minLength: 12)
            Text(Formatters.tokens(v)).font(.system(size: 11, weight: .medium)).monospacedDigit()
        }
    }
}

// MARK: - Tables

struct EmptyStateView: View {
    var body: some View {
        ContentUnavailableView("没有匹配的数据", systemImage: "tray", description: Text("调整时间范围、来源或搜索关键词试试"))
    }
}

struct ProjectsPage: View {
    @ObservedObject var store: UsageStore

    var body: some View {
        let rows = (store.snapshot?.projects ?? []).sorted(using: store.projectSort)
        let maxTok = Double(max(1, rows.map(\.totalTokens).max() ?? 1))
        Group {
            if rows.isEmpty && store.snapshot != nil {
                EmptyStateView()
            } else {
                Table(rows, sortOrder: $store.projectSort) {
                    TableColumn("项目", value: \.project) { r in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(r.project).lineLimit(1).help(r.projectPath)
                            if !r.projectPath.isEmpty {
                                Text(r.projectPath)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                        .padding(.vertical, 3)
                    }
                    .width(min: 108, ideal: 128)

                    TableColumn("来源", value: \.providerKey) { r in ProviderDots(providers: r.providers) }
                        .width(54)

                    TableColumn("会话", value: \.sessionCount) { r in
                        Text("\(r.sessionCount)").monospacedDigit().frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .width(42)

                    TableColumn("调用", value: \.calls) { r in
                        Text(Formatters.integer(r.calls)).monospacedDigit().frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .width(min: 48, ideal: 51, max: 72)

                    TableColumn("Token", value: \.totalTokens) { r in
                        HStack(spacing: 10) {
                            InlineBar(ratio: Double(r.totalTokens) / maxTok, color: Palette.provider(r.dominantProvider).opacity(0.85))
                            Text(Formatters.tokens(r.totalTokens))
                                .monospacedDigit()
                                .frame(width: 58, alignment: .trailing)
                        }
                    }
                    .width(min: 80, ideal: 90)

                    TableColumn("缓存命中", value: \.hitRate) { r in
                        Text(Formatters.percent(r.hitRate)).monospacedDigit().foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .width(min: 60, ideal: 62, max: 82)

                    TableColumn("成本估算", value: \.cost) { r in
                        Text("≈" + Formatters.usd(r.cost))
                            .monospacedDigit()
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .help(CostEstimateCopy.tooltip)
                    }
                    .width(min: 68, ideal: 74, max: 96)

                    TableColumn("明细") { r in
                        Button("会话 →") {
                            store.drillDownToProject(r.project)
                        }
                        .buttonStyle(.link)
                        .font(.system(size: 12))
                        .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .width(51)
                }
                .tableStyle(.inset(alternatesRowBackgrounds: false))
                .contextMenu(forSelectionType: ProjectRow.ID.self) { ids in
                    if let pid = ids.first, let row = rows.first(where: { $0.id == pid }) {
                        Button("查看「\(row.project)」全部会话") {
                            store.drillDownToProject(row.project)
                        }
                        if !row.projectPath.isEmpty {
                            Button("复制项目路径") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(row.projectPath, forType: .string)
                            }
                        }
                    }
                } primaryAction: { ids in
                    if let pid = ids.first, let row = rows.first(where: { $0.id == pid }) {
                        store.drillDownToProject(row.project)
                    }
                }
            }
        }
    }
}

struct SessionsPage: View {
    @ObservedObject var store: UsageStore

    var body: some View {
        let rows = (store.snapshot?.sessions ?? []).sorted(using: store.sessionSort)
        let autoCount = store.snapshot?.automatedSessionCount ?? 0
        let hasDrillFilter = (store.projectFilter != nil && !store.projectFilter!.isEmpty)
            || (store.branchFilter != nil && !store.branchFilter!.isEmpty)
            || store.dayFilter != nil
            || store.hourFilter != nil
            || (store.modelFilter != nil && !store.modelFilter!.isEmpty)
        let showHeaderBar = hasDrillFilter || autoCount > 0 || store.hideAutomatedSessions

        VStack(spacing: 0) {
            if showHeaderBar {
                HStack(spacing: 8) {
                    if hasDrillFilter {
                        Image(systemName: "line.3.horizontal.decrease.circle.fill")
                            .foregroundStyle(Palette.action)
                            .font(.system(size: 12))
                        Text("筛选")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)

                        if let pf = store.projectFilter, !pf.isEmpty {
                            filterPill(label: "项目：\(pf)") { store.projectFilter = nil }
                        }
                        if let bf = store.branchFilter, !bf.isEmpty {
                            filterPill(label: "分支：\(bf)") { store.branchFilter = nil }
                        }
                        if let df = store.dayFilter {
                            filterPill(label: "日期：\(Formatters.monthDay.string(from: df))") {
                                store.dayFilter = nil
                                store.hourFilter = nil
                            }
                        }
                        if let hf = store.hourFilter {
                            filterPill(label: String(format: "时段：%02d:00–%02d:00", hf, (hf + 1) % 24)) {
                                store.hourFilter = nil
                            }
                        }
                        if let mf = store.modelFilter, !mf.isEmpty {
                            filterPill(label: "模型：\(mf)") { store.modelFilter = nil }
                        }
                        Button("清除筛选") {
                            store.clearSessionDrillFilters()
                        }
                        .buttonStyle(.link)
                        .font(.system(size: 12))
                    } else {
                        Text("共显示 \(rows.count) 条会话")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }

                    Spacer()

                    if autoCount > 0 || store.hideAutomatedSessions {
                        Button {
                            store.hideAutomatedSessions.toggle()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: store.hideAutomatedSessions ? "checkmark.circle.fill" : "eye.slash")
                                    .font(.system(size: 11))
                                Text(store.hideAutomatedSessions
                                     ? "已隐藏自动评审与子代理 (\(autoCount))"
                                     : "隐藏自动评审与子代理 (\(autoCount))")
                                    .font(.system(size: 11.5, weight: store.hideAutomatedSessions ? .semibold : .regular))
                                    .monospacedDigit()
                            }
                            .foregroundStyle(store.hideAutomatedSessions ? Palette.action : .secondary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3.5)
                            .background(
                                Capsule().fill(store.hideAutomatedSessions ? Palette.action.opacity(0.12) : Color.primary.opacity(0.05))
                            )
                            .overlay(
                                Capsule().strokeBorder(store.hideAutomatedSessions ? Palette.action.opacity(0.28) : Color.primary.opacity(0.08))
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color.primary.opacity(0.025))
                Divider()
            }

            if rows.isEmpty && store.snapshot != nil {
                EmptyStateView()
            } else {
                GeometryReader { geometry in
                    let selected = store.inspectedSession
                    let inspectorWidth: CGFloat = geometry.size.width < 850 ? 314 : 348
                    let available = geometry.size.width - (selected == nil ? 0 : inspectorWidth + 1)
                    HStack(spacing: 0) {
                        sessionTable(rows, compact: available < 720)
                        if let selected {
                            Divider()
                            SessionInspectorPane(store: store, session: selected)
                                .frame(width: inspectorWidth)
                                .background(Palette.canvas)
                        }
                    }
                }
            }
        }
    }

    // Separate table declarations also work on macOS 14.0–14.3, before conditional columns.
    private func sessionTable(_ rows: [SessionRow], compact: Bool) -> some View {
        Group {
            if compact {
                Table(rows, selection: $store.selectedSessionId, sortOrder: $store.sessionSort) {
                    TableColumn("会话", value: \.title) { sessionTitle($0, compact: true) }
                        .width(min: 125, ideal: 151)
                    TableColumn("峰值上下文", value: \.peakContextTokens) { row in
                        Text(Formatters.tokens(row.peakContextTokens)).monospacedDigit()
                            .foregroundStyle(row.peakContextRatio > 0.80 ? Color.orange : Color.primary)
                    }
                    .width(88)
                    TableColumn("Token", value: \.totalTokens) { row in
                        Text(Formatters.tokens(row.totalTokens)).monospacedDigit()
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .width(72)
                }
            } else {
                Table(rows, selection: $store.selectedSessionId, sortOrder: $store.sessionSort) {
                    TableColumn("会话", value: \.title) { sessionTitle($0, compact: false) }
                        .width(min: 145, ideal: 152)
                    TableColumn("来源", value: \.sourceTag) { r in
                        HStack(spacing: 6) {
                            Dot(color: Palette.provider(r.provider), size: 7)
                            Text(Palette.sourceName(r.sourceTag)).lineLimit(1)
                        }
                    }
                    .width(min: 85, ideal: 88, max: 140)

                    TableColumn("模型", value: \.primaryModel) { r in
                        Text(r.primaryModel).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .width(min: 86, ideal: 88, max: 185)

                    TableColumn("峰值上下文", value: \.peakContextTokens) { r in
                        HStack(spacing: 8) {
                            InlineBar(ratio: r.peakContextRatio, color: r.peakContextRatio > 0.80 ? Color(nsColor: .systemOrange) : Color.primary.opacity(0.35))
                                .frame(width: 42)
                            Text(Formatters.tokens(r.peakContextTokens)).monospacedDigit()
                        }
                    }
                    .width(min: 104, ideal: 105, max: 136)

                    TableColumn("Token", value: \.totalTokens) { r in
                        Text(Formatters.tokens(r.totalTokens)).monospacedDigit().frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .width(72)

                    TableColumn("最近活跃", value: \.updatedAt) { r in
                        Text(Formatters.relative(r.updatedAt)).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                    }
                    .width(min: 80, ideal: 80, max: 121)
                }
            }
        }
        .tableStyle(.inset(alternatesRowBackgrounds: false))
        .contextMenu(forSelectionType: SessionRow.ID.self) { ids in
            if let sid = ids.first, let row = rows.first(where: { $0.id == sid }) {
                Button("查看上下文膨胀诊断") {
                    store.selectedSessionId = row.id
                }
                Button("只看项目「\(row.project)」") {
                    store.projectFilter = row.project
                }
                if !row.primaryModel.isEmpty {
                    Button("只看模型「\(row.primaryModel)」") {
                        store.modelFilter = row.primaryModel
                    }
                }
                if !row.gitBranch.isEmpty {
                    Button("只看分支「\(row.gitBranch)」") {
                        store.branchFilter = row.gitBranch
                    }
                }
                Divider()
                Button("复制会话标题") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(row.title, forType: .string)
                }
                Button("复制会话 ID") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(row.sessionId, forType: .string)
                }
            }
        }
    }

    private func sessionTitle(_ row: SessionRow, compact: Bool) -> some View {
        let source = Palette.sourceName(row.sourceTag)
        let multiDevice = (store.snapshot?.devices.count ?? 0) > 1
        let details = [multiDevice ? row.deviceName : "", row.project,
                       compact ? row.primaryModel : row.gitBranch].filter { !$0.isEmpty }
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                if compact { Dot(color: Palette.provider(row.provider), size: 7) }
                Text(row.title).lineLimit(1)
                if row.isAutomated {
                    Text(row.isSubagent ? "子代理" : "自动评审")
                        .font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.15)))
                }
            }
            Text(details.joined(separator: " · ")).font(.caption)
                .foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(.vertical, 3)
        .help("\(row.title)\n\(source) · \(row.primaryModel) · \(Formatters.relative(row.updatedAt))")
    }

    private func filterPill(label: String, onRemove: @escaping () -> Void) -> some View {
        HStack(spacing: 5) {
            Text(label)
                .font(.system(size: 11.5, weight: .medium))
            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 3)
        .background(Capsule().fill(Color.primary.opacity(0.08)))
    }
}

struct SessionInspectorPane: View {
    @ObservedObject var store: UsageStore
    let session: SessionRow

    @ViewState private var hoveredStep: Int?
    @ViewState private var pinnedStep: Int?

    private func topSpikeSteps(in steps: [SessionStepPoint]) -> [SessionStepPoint] {
        guard session.isLocalDevice, steps.count >= 3 else { return [] }
        let ranked = steps.sorted { a, b in
            let aJump = max(0, a.contextDelta)
            let bJump = max(0, b.contextDelta)
            if aJump != bJump { return aJump > bJump }
            if a.costUSD != b.costUSD { return a.costUSD > b.costUSD }
            return a.uncachedInput > b.uncachedInput
        }
        return Array(ranked.filter { $0.contextDelta > 0 || $0.costUSD >= 0.01 || $0.uncachedInput > 0 }.prefix(3))
    }

    var body: some View {
        let steps = store.inspectedSessionSteps
        let speedTotals = store.inspectedSessionSpeed
        let accent = Palette.provider(session.provider)
        let warnThreshold: Double? = session.contextWindow > 0 ? Double(session.contextWindow) * 0.8 : nil
        let activeStepNum = hoveredStep ?? pinnedStep
        let activeStep = activeStepNum.flatMap { num in steps.first(where: { $0.step == num }) }
        let spikes = topSpikeSteps(in: steps)

        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // Header
                HStack(alignment: .top, spacing: 8) {
                    Dot(color: accent, size: 8)
                        .padding(.top, 5)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(session.title)
                            .font(.system(size: 13.5, weight: .semibold))
                            .lineLimit(2)
                        let metaParts = [
                            session.project,
                            session.gitBranch,
                            Palette.sourceName(session.sourceTag),
                            session.deviceName
                        ].filter { !$0.isEmpty }
                        Text(metaParts.joined(separator: " · "))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Button {
                        store.selectedSessionId = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 15))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .help("关闭详情")
                }

                // 2x2 Mini KPIs
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 10) {
                    GridRow {
                        miniStat(
                            title: "累计 Token",
                            value: Formatters.tokens(session.totalTokens),
                            sub: "\(session.calls) 次调用"
                        )
                        miniStat(
                            title: "峰值上下文",
                            value: Formatters.tokens(session.peakContextTokens),
                            sub: session.contextWindow > 0
                                ? "窗口占比 \(Int((session.peakContextRatio * 100).rounded()))%"
                                : "单步最大体积"
                        )
                    }
                    GridRow {
                        miniStat(
                            title: "缓存命中率",
                            value: Formatters.percent(session.bucket.cacheHitRate),
                            sub: "预计净省 ≈\(Formatters.usd(session.bucket.cacheSavingsUSD))"
                        )
                        miniStat(
                            title: CostEstimateCopy.title,
                            value: "≈" + Formatters.usd(session.bucket.estCostUSD),
                            sub: "非实际账单 · \(session.primaryModel)"
                        )
                        .help(CostEstimateCopy.tooltip)
                    }
                }

                // Context Growth Chart
                contextGrowthSection(
                    steps: steps,
                    activeStep: activeStep,
                    warnThreshold: warnThreshold,
                    accent: accent
                )

                // Top Context Spike / High-Cost Steps
                if !spikes.isEmpty {
                    spikeStepsSection(spikes: spikes, accent: accent)
                }

                // Token structure & speed breakdown
                tokenBreakdownSection(speedTotals: speedTotals)

                // Quick actions
                HStack(spacing: 8) {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(session.sessionId, forType: .string)
                    } label: {
                        Label("复制会话 ID", systemImage: "doc.on.doc")
                            .font(.system(size: 11.5))
                    }
                    .controlSize(.small)

                    if session.isLocalDevice, let localDir = resolvedLocalPath {
                        Button {
                            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: localDir)
                        } label: {
                            Label("打开目录", systemImage: "folder")
                                .font(.system(size: 11.5))
                        }
                        .controlSize(.small)
                    }
                }
            }
            .padding(16)
        }
        .background(Color.primary.opacity(0.015))
        .onChange(of: session.id) { _, _ in
            hoveredStep = nil
            pinnedStep = nil
        }
    }

    @ViewBuilder
    private func contextGrowthSection(
        steps: [SessionStepPoint],
        activeStep: SessionStepPoint?,
        warnThreshold: Double?,
        accent: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(session.isLocalDevice ? "上下文体积增长曲线" : "单次上下文体积趋势（按小时均值）")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                if pinnedStep != nil {
                    Button {
                        pinnedStep = nil
                        hoveredStep = nil
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "pin.slash.fill")
                            Text("取消锁定")
                        }
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Palette.action)
                    }
                    .buttonStyle(.plain)
                } else {
                    let countText = session.isLocalDevice
                        ? (steps.count > 1 ? "共 \(steps.count) 步" : "单步记录")
                        : "共 \(steps.count) 个活跃小时"
                    Text(countText)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
            }

            if let pt = activeStep {
                let deltaSign = pt.contextDelta >= 0 ? "+" : "-"
                let deltaText = "\(deltaSign)\(Formatters.tokens(abs(pt.contextDelta)))"
                let stepDetail = "上下文 \(Formatters.tokens(pt.contextTokens)) (\(deltaText)) · 新增 \(Formatters.tokens(pt.uncachedInput)) · 缓存 \(Formatters.tokens(pt.cacheRead)) · 输出 \(Formatters.tokens(pt.output))"
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        if pinnedStep == pt.step {
                            Image(systemName: "pin.fill")
                                .font(.system(size: 8.5))
                                .foregroundStyle(Palette.action)
                        }
                        Text("#\(pt.step) · \(Formatters.timeOnly.string(from: pt.timestamp))")
                            .fontWeight(.semibold)
                        Text(pt.model)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text("≈" + Formatters.usd(pt.costUSD))
                            .fontWeight(.medium)
                            .foregroundStyle(accent)
                    }
                    Text(stepDetail)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                }
                .font(.system(size: 10.5))
                .monospacedDigit()
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(accent.opacity(0.09)))
            }

            if steps.count >= 2 {
                Chart {
                    ForEach(steps) { pt in
                        AreaMark(
                            x: .value("步", pt.step),
                            y: .value("上下文", Double(pt.contextTokens))
                        )
                        .foregroundStyle(
                            LinearGradient(
                                colors: [accent.opacity(0.28), accent.opacity(0.03)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .interpolationMethod(.catmullRom)

                        LineMark(
                            x: .value("步", pt.step),
                            y: .value("上下文", Double(pt.contextTokens))
                        )
                        .foregroundStyle(accent)
                        .lineStyle(StrokeStyle(lineWidth: 2))
                        .interpolationMethod(.catmullRom)
                    }

                    if let pt = activeStep {
                        RuleMark(x: .value("步", pt.step))
                            .foregroundStyle(accent.opacity(0.45))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 2]))
                        PointMark(
                            x: .value("步", pt.step),
                            y: .value("上下文", Double(pt.contextTokens))
                        )
                        .foregroundStyle(accent)
                        .symbolSize(48)
                    }

                    if let th = warnThreshold, session.peakContextRatio >= 0.55 {
                        RuleMark(y: .value("警戒线", th))
                            .foregroundStyle(Color(nsColor: .systemOrange).opacity(0.75))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    }
                }
                .chartOverlay { proxy in
                    GeometryReader { geo in
                        Rectangle().fill(Color.clear).contentShape(Rectangle())
                            .onContinuousHover { phase in
                                switch phase {
                                case .active(let loc):
                                    hoveredStep = resolveStep(at: loc, totalSteps: steps.count, proxy: proxy, geo: geo)
                                case .ended:
                                    hoveredStep = nil
                                }
                            }
                            .gesture(
                                SpatialTapGesture().onEnded { val in
                                    guard let target = resolveStep(at: val.location, totalSteps: steps.count, proxy: proxy, geo: geo) else {
                                        pinnedStep = nil
                                        return
                                    }
                                    pinnedStep = (pinnedStep == target) ? nil : target
                                }
                            )
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { v in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                            .foregroundStyle(Color.primary.opacity(0.10))
                        AxisValueLabel {
                            if let d = v.as(Double.self) {
                                Text(Formatters.compactTokens(Int64(d)))
                                    .font(.system(size: 9.5))
                                    .monospacedDigit()
                            }
                        }
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 4)) { v in
                        AxisValueLabel {
                            if let s = v.as(Int.self) {
                                Text("#\(s)")
                                    .font(.system(size: 9.5))
                                    .monospacedDigit()
                            }
                        }
                    }
                }
                .frame(height: 148)
            } else {
                InlineBar(ratio: max(0.08, session.peakContextRatio), color: accent, height: 6)
                    .padding(.vertical, 6)
            }

            Text(diagnosisText(stepCount: steps.count))
                .font(.system(size: 11))
                .foregroundStyle(session.peakContextRatio >= 0.78 ? Color(nsColor: .systemOrange) : .secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.035)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.07)))
    }

    private func resolveStep(at location: CGPoint, totalSteps: Int, proxy: ChartProxy, geo: GeometryProxy) -> Int? {
        guard totalSteps > 0, let pf = proxy.plotFrame else { return nil }
        let rect = geo[pf]
        guard rect.width > 0, rect.contains(location) else { return nil }
        let relX = location.x - rect.minX
        if let rawStep: Int = proxy.value(atX: relX) {
            return max(1, min(totalSteps, rawStep))
        }
        let frac = max(0, min(1, relX / rect.width))
        return max(1, min(totalSteps, Int((frac * CGFloat(max(1, totalSteps - 1))).rounded()) + 1))
    }

    private func spikeStepsSection(spikes: [SessionStepPoint], accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("上下文激增与高消耗步骤")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("点击定位曲线")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }
            ForEach(spikes) { pt in
                let selected = (pinnedStep == pt.step)
                let jumpText = pt.contextDelta >= 0
                    ? "+\(Formatters.tokens(pt.contextDelta))"
                    : "-\(Formatters.tokens(abs(pt.contextDelta)))"
                Button {
                    pinnedStep = selected ? nil : pt.step
                } label: {
                    HStack(spacing: 6) {
                        Text("#\(pt.step)")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(selected ? accent : .primary)
                            .frame(width: 30, alignment: .leading)
                        Text("上下文 \(jumpText)")
                            .font(.system(size: 11, weight: .medium))
                        Text("· 新增 \(Formatters.tokens(pt.uncachedInput))")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text("≈" + Formatters.usd(pt.costUSD))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .monospacedDigit()
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4.5)
                }
                .buttonStyle(NavigationRowStyle(selected: selected))
                .onHover { inside in
                    if inside { hoveredStep = pt.step }
                    else if hoveredStep == pt.step { hoveredStep = nil }
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.035)))
    }

    @ViewBuilder
    private func tokenBreakdownSection(speedTotals: SpeedTotals?) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Token 构成明细")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.secondary)
            let tot = Double(max(1, session.totalTokens))
            breakdownRow("缓存读取", amount: session.bucket.cacheRead, ratio: Double(session.bucket.cacheRead) / tot, color: Palette.cache)
            if session.bucket.cacheWrite > 0 {
                breakdownRow("缓存写入", amount: session.bucket.cacheWrite, ratio: Double(session.bucket.cacheWrite) / tot, color: Palette.partner)
            }
            breakdownRow("新增输入", amount: session.bucket.uncachedInput, ratio: Double(session.bucket.uncachedInput) / tot, color: Palette.fresh)
            breakdownRow("模型输出", amount: session.bucket.output, ratio: Double(session.bucket.output) / tot, color: Palette.output)
            if session.bucket.reasoning > 0 {
                let outShare = session.bucket.output > 0
                    ? min(100.0, Double(session.bucket.reasoning) / Double(session.bucket.output) * 100.0)
                    : 0.0
                let shareText = "\(Formatters.tokens(session.bucket.reasoning)) · 占输出 \(Formatters.percent(outShare, digits: 0))"
                HStack {
                    Text("└ 思维链推理")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(shareText)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.035)))

        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                CostEstimateBadge(compact: true)
                Spacer()
                CostEstimateInfoButton(labelText: "查看估算公式")
            }
            Text("成本按模型公开 API 单价对新增输入、缓存读写与含推理输出折算，非实际账单。")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(0.025)))

        if let speed = speedTotals, (speed.fastCalls > 0 || speed.standardTokens > 0 || speed.ultrafastTokens > 0) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Palette.codex)
                    Text("Codex 速度模式与折算")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("快速占比 \(speed.fastLabel)")
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(Palette.codex)
                }
                detailKV("快速 / 标准 Token", "\(Formatters.tokens(speed.fastTokens)) / \(Formatters.tokens(speed.standardTokens))")
                if let adj = speed.roundedAmount {
                    detailKV("套餐折算用量", "\(Formatters.tokens(adj)) (\(speed.rule))")
                }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Palette.codex.opacity(0.06)))
        }
    }

    private func breakdownRow(_ label: String, amount: Int64, ratio: Double, color: Color) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .frame(width: 54, alignment: .leading)
            InlineBar(ratio: ratio, color: color, height: 4.5)
            Text(Formatters.tokens(amount))
                .font(.system(size: 11.5, weight: .medium))
                .monospacedDigit()
                .frame(width: 52, alignment: .trailing)
            Text(Formatters.percent(ratio * 100, digits: 0))
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
                .monospacedDigit()
                .frame(width: 32, alignment: .trailing)
        }
    }

    private var resolvedLocalPath: String? {
        guard !session.projectPath.isEmpty, !session.projectPath.contains("*") else { return nil }
        let expanded = NSString(string: session.projectPath).expandingTildeInPath
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: expanded, isDirectory: &isDir), isDir.boolValue {
            return expanded
        }
        return nil
    }

    private func diagnosisText(stepCount: Int) -> String {
        if session.peakContextRatio >= 0.78 {
            return "峰值已达上下文窗口 \(Int((session.peakContextRatio * 100).rounded()))%，后半程每轮调用均重复搬运大上下文，建议适时执行 /compact 压缩历史。"
        }
        if stepCount >= 30 && session.peakContextTokens >= 150_000 {
            return "长会话已累计 \(stepCount) 步（峰值 \(Formatters.tokens(session.peakContextTokens))），阶段性新开会话或 /compact 可显著降低后续消耗。"
        }
        return "上下文体积健康（峰值 \(Formatters.tokens(session.peakContextTokens))），缓存命中率 \(Formatters.percent(session.bucket.cacheHitRate))。"
    }

    private func miniStat(title: String, value: String, sub: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
            Text(sub)
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.04)))
    }

    private func detailKV(_ k: String, _ v: String) -> some View {
        HStack {
            Text(k)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            Spacer()
            Text(v)
                .font(.system(size: 11.5, weight: .medium))
                .monospacedDigit()
        }
    }
}

struct ModelsPage: View {
    @ObservedObject var store: UsageStore

    var body: some View {
        let rows = (store.snapshot?.models ?? []).sorted(using: store.modelSort)
        let maxTok = Double(max(1, rows.map(\.totalTokens).max() ?? 1))
        Group {
            if rows.isEmpty && store.snapshot != nil {
                EmptyStateView()
            } else {
                Table(rows, sortOrder: $store.modelSort) {
                    TableColumn("模型", value: \.model) { r in
                        HStack(spacing: 8) {
                            Dot(color: Palette.provider(r.provider), size: 7)
                            Text(r.model).lineLimit(1).help(r.model)
                        }
                    }
                    .width(min: 104, ideal: 112)

                    TableColumn("调用", value: \.calls) { r in
                        Text(Formatters.integer(r.calls)).monospacedDigit().frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .width(min: 48, ideal: 51, max: 72)

                    TableColumn("新增输入", value: \.uncached) { r in
                        Text(Formatters.tokens(r.uncached)).monospacedDigit().foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .width(min: 60, ideal: 62, max: 88)

                    TableColumn("输出", value: \.output) { r in
                        Text(Formatters.tokens(r.output)).monospacedDigit().foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .width(min: 48, ideal: 54, max: 72)

                    TableColumn("Token", value: \.totalTokens) { r in
                        HStack(spacing: 10) {
                            InlineBar(ratio: Double(r.totalTokens) / maxTok, color: Palette.provider(r.provider).opacity(0.85))
                            Text(Formatters.tokens(r.totalTokens)).monospacedDigit().frame(width: 58, alignment: .trailing)
                        }
                    }
                    .width(min: 80, ideal: 90)

                    TableColumn("缓存命中", value: \.hitRate) { r in
                        Text(Formatters.percent(r.hitRate)).monospacedDigit().foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .width(min: 60, ideal: 62, max: 82)

                    TableColumn("成本估算", value: \.cost) { r in
                        Text("≈" + Formatters.usd(r.cost))
                            .monospacedDigit()
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .help(CostEstimateCopy.tooltip)
                    }
                    .width(min: 68, ideal: 74, max: 96)

                    TableColumn("明细") { r in
                        Button("会话 →") {
                            store.drillDownToModel(r.model)
                        }
                        .buttonStyle(.link)
                        .font(.system(size: 12))
                        .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .width(51)
                }
                .tableStyle(.inset(alternatesRowBackgrounds: false))
                .contextMenu(forSelectionType: ModelRow.ID.self) { ids in
                    if let mid = ids.first, let row = rows.first(where: { $0.id == mid }) {
                        Button("查看「\(row.model)」全部会话") {
                            store.drillDownToModel(row.model)
                        }
                    }
                } primaryAction: { ids in
                    if let mid = ids.first, let row = rows.first(where: { $0.id == mid }) {
                        store.drillDownToModel(row.model)
                    }
                }
            }
        }
    }
}
