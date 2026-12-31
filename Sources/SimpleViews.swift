import SwiftUI
import AppKit
import Charts

// MARK: - Cost Estimate Disclaimer & Methodology Popover

struct CostEstimateBadge: View {
    var compact: Bool = false

    var body: some View {
        Text(CostEstimateCopy.badge)
            .font(.system(size: compact ? 9.5 : 10.5, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, compact ? 5.5 : 7)
            .padding(.vertical, compact ? 1.5 : 2)
            .background(Capsule().fill(Color.primary.opacity(0.06)))
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.6))
    }
}

struct CostEstimateInfoButton: View {
    var labelText: String? = nil
    @ViewState private var showingPopover = false

    var body: some View {
        Button {
            showingPopover.toggle()
        } label: {
            if let labelText {
                HStack(spacing: 3.5) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 11))
                    Text(labelText)
                        .font(.system(size: 11))
                }
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            } else {
                Image(systemName: "info.circle")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .help(CostEstimateCopy.tooltip)
        .accessibilityLabel("查看等效 API 成本估算口径")
        .popover(isPresented: $showingPopover, arrowEdge: .bottom) {
            CostMethodologyPopoverView()
        }
    }
}

struct CostMethodologyPopoverView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "dollarsign.circle")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Palette.partner)
                Text("等效 API 成本估算口径")
                    .font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 4)
                CostEstimateBadge(compact: true)
            }

            Text(CostEstimateCopy.summary)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Text(CostEstimateCopy.formula)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.05)))

            VStack(alignment: .leading, spacing: 5) {
                ForEach(CostEstimateCopy.bullets, id: \.self) { line in
                    HStack(alignment: .top, spacing: 6) {
                        Text("•")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.secondary)
                        Text(line)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 360)
    }
}

// MARK: - View Mode One-Click Switcher

struct ViewModeSwitcher: View {
    @ObservedObject var store: UsageStore
    var compact: Bool = false

    var body: some View {
        SlidingPicker(
            title: "视图模式",
            selection: $store.viewMode,
            options: ViewMode.allCases,
            compact: compact
        ) { mode in
            mode.shortLabel
        }
        .help("一键切换简洁视图与专业视图（自动记住选择，快捷键 ⇧⌘M）")
    }
}

// MARK: - Simple Dashboard View (Main Window Default)

struct SimpleDashboardView: View {
    @ObservedObject var store: UsageStore
    @ViewState private var expandedRowIds: Set<String> = []

    var includeExpandedPreview: Bool = false

    private var snap: DashboardSnapshot { store.overview ?? store.snapshot ?? .placeholder }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let update = store.availableUpdate {
                    simpleUpdateBanner(update)
                }
                SimpleQuotaSection(store: store, compact: false)
                SimpleTodayAndTrendCard(store: store, snap: snap)
                SimpleActivityListCard(
                    store: store,
                    snap: snap,
                    expandedRowIds: $expandedRowIds,
                    forceExpandFirst: includeExpandedPreview
                )
                proFooterPrompt
            }
            .frame(maxWidth: 940)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 24)
            .padding(.vertical, 22)
        }
        .background(Palette.canvas)
        .redacted(reason: (store.overview == nil && store.snapshot == nil) ? .placeholder : [])
    }

    private func simpleUpdateBanner(_ upd: GitHubRelease) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 15))
                .foregroundStyle(Palette.action)
            VStack(alignment: .leading, spacing: 2) {
                Text("新版本 v\(upd.version) 已下载并通过校验")
                    .font(.system(size: 12.5, weight: .semibold))
                Text(store.isUpdatingApp ? store.updateStatusText : "点击右侧按钮即可安全替换并重启应用")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(store.isUpdatingApp ? "正在安装…" : "重启安装") {
                store.installAvailableUpdate()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(store.isUpdatingApp || store.isCheckingUpdate)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.action.opacity(0.10)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.action.opacity(0.24)))
    }

    private var proFooterPrompt: some View {
        HStack(spacing: 10) {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            Text("需要额度历史对比、项目/模型透视、多维搜索筛选或 CSV/JSON/Markdown 导出？")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Button {
                store.viewMode = .pro
            } label: {
                HStack(spacing: 4) {
                    Text("切换到专业视图")
                    Image(systemName: "arrow.right")
                        .imageScale(.small)
                }
                .font(.system(size: 12, weight: .semibold))
            }
            .buttonStyle(.link)
        }
        .padding(.horizontal, 6)
        .padding(.top, 2)
    }
}

// MARK: - Section 1: Remaining Quota & Reset Time

struct SimpleQuotaSection: View {
    @ObservedObject var store: UsageStore
    let compact: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        TimelineView(.everyMinute) { _ in
            let now = Date()
            let groups = store.quotaGroups
            VStack(alignment: .leading, spacing: compact ? 10 : 14) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("剩余额度与重置时间")
                        .font(compact ? .system(size: 12.5, weight: .semibold) : .cardTitle)
                    if !compact, (store.overview?.devices.count ?? 0) > 1 {
                        Text("所有已连接设备")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if !groups.isEmpty {
                        Button {
                            store.openQuotaHistoryInPro()
                        } label: {
                            HStack(spacing: 3) {
                                Text("额度历史")
                                Image(systemName: "chevron.right").imageScale(.small)
                            }
                            .font(.system(size: compact ? 11.5 : 12.5))
                        }
                        .buttonStyle(.link)
                    }
                }

                if groups.isEmpty {
                    Label("暂未收到额度读数。使用 Codex 或启动 Antigravity 后会自动显示剩余额度与重置时间。", systemImage: "clock")
                        .font(compact ? .caption : .callout)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, compact ? 4 : 6)
                } else if compact {
                    VStack(spacing: 10) {
                        ForEach(groups) { group in
                            if group.id != groups.first?.id { Divider() }
                            poolBlock(group, now: now)
                        }
                    }
                } else {
                    HStack(alignment: .top, spacing: 14) {
                        ForEach(groups) { group in
                            poolBlock(group, now: now)
                                .padding(15)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                                .background(
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .fill(Color.primary.opacity(scheme == .dark ? 0.045 : 0.028))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.7)
                                )
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            .modifier(SimpleCardContainer(enabled: true, padding: compact ? 13 : 18))
        }
    }

    private func poolBlock(_ group: QuotaGroup, now: Date) -> some View {
        let palette = DialPalette(dark: scheme == .dark)
        let plan = group.rate.planType
        let showPlan = !plan.isEmpty && plan.lowercased() != "unknown"
        let fastStatus = store.quotaStatuses.first { $0.id.pool == group.pool && $0.fast }
        return VStack(alignment: .leading, spacing: compact ? 8 : 12) {
            HStack(spacing: 6) {
                Dot(color: group.pool.tint, size: 8)
                Text(group.pool.name)
                    .font(.system(size: compact ? 13 : 14.5, weight: .semibold))
                if showPlan {
                    Text(plan.uppercased())
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.primary.opacity(0.06)))
                }
                Spacer(minLength: 4)
                if let fastStatus {
                    Text("\(fastStatus.id.period.tag) 消耗偏快")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.orange)
                }
            }

            VStack(alignment: .leading, spacing: compact ? 8 : 11) {
                ForEach(group.windows) { item in
                    if item.id != group.windows.first?.id && !compact {
                        Divider().opacity(0.55)
                    }
                    windowRow(item, pool: group.pool, palette: palette, now: now)
                }
            }
        }
    }

    private func windowRow(_ item: QuotaGroup.Window, pool: QuotaPool, palette: DialPalette, now: Date) -> some View {
        let period = QuotaPeriod(rawValue: item.value.windowMinutes)
        let reading = period.flatMap { _ in
            QuotaDial.Reading(window: item.value, pool: pool, now: now, observedAt: item.observedAt)
        }
        let tint = palette.color(pool, reading)
        let remRatio: Double = {
            guard let reading, reading.age != .expired else { return 0 }
            return min(1.0, max(0.0, reading.remaining / 100.0))
        }()
        let remainingHeadline: String = {
            guard let reading else { return "—" }
            switch reading.age {
            case .expired: return "待更新"
            case .stale: return "上次余 \(reading.label)"
            case .fresh: return "剩余 \(reading.label)"
            }
        }()
        let resetSummary = resetText(item: item, reading: reading, now: now)

        return VStack(alignment: .leading, spacing: compact ? 4.5 : 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(item.value.windowLabel)
                    .font(.system(size: compact ? 11.5 : 12.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Text(remainingHeadline)
                    .font(.system(size: compact ? 15 : 21, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(reading?.age == .fresh ? tint : .secondary)
                    .rollingNumber(reading?.age == .fresh ? reading?.remaining : nil)
            }
            InlineBar(
                ratio: remRatio,
                color: reading?.age == .fresh ? tint : Color.secondary.opacity(0.45),
                height: compact ? 5 : 6.5
            )
            HStack(spacing: 4) {
                Image(systemName: "clock")
                    .font(.system(size: compact ? 9.5 : 10.5))
                    .foregroundStyle(.tertiary)
                Text(resetSummary)
                    .font(.system(size: compact ? 11 : 12))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
            }
        }
    }

    private func resetText(item: QuotaGroup.Window, reading: QuotaDial.Reading?, now: Date) -> String {
        guard let reading else { return item.value.countdownText(now: now) }
        if reading.age == .expired {
            return "上轮已到重置点，等待新读数"
        }
        if let resetDate = reading.reset {
            let exact = Formatters.dateTimeShort.string(from: resetDate)
            return "\(item.value.shortCountdownText(now: now))（\(exact)）"
        }
        if item.value.isIdleFull(now: now) {
            return "满额待用 · 首次调用起算周期"
        }
        return item.value.countdownText(now: now)
    }
}

private struct SimpleCardContainer: ViewModifier {
    let enabled: Bool
    let padding: CGFloat
    func body(content: Content) -> some View {
        if enabled {
            content.card(padding: padding)
        } else {
            content
        }
    }
}

// MARK: - Section 2: Today Usage & One Simple Trend Chart

struct SimpleTodayAndTrendCard: View {
    @ObservedObject var store: UsageStore
    let snap: DashboardSnapshot
    @ViewState private var hoveredDay: Date?
    @ViewState private var hoveredHour: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .bottom, spacing: 16) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Image(systemName: "sun.max.fill")
                            .foregroundStyle(.orange)
                        Text("今日用量")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(Formatters.tokens(snap.today.totalTokens))
                            .font(.system(size: 38, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .rollingNumber(Double(snap.today.totalTokens))
                        Text("Token")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .help("\(Formatters.integer(Int(snap.today.totalTokens))) Token")

                    let summaryLine = "今日 \(Formatters.integer(snap.today.calls)) 次调用 · 近 7 天合计 \(Formatters.tokens(snap.last7Days.totalTokens)) Token"
                    Text(summaryLine)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }

                Spacer(minLength: 12)

                VStack(alignment: .trailing, spacing: 5) {
                    HStack(spacing: 5) {
                        CostEstimateBadge(compact: true)
                        CostEstimateInfoButton()
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text("今日 API 成本估算")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                        Text("≈" + Formatters.usd(snap.today.estCostUSD))
                            .font(.system(size: 18, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                    }
                    .help(CostEstimateCopy.tooltip)
                    Text(CostEstimateCopy.shortCaption)
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
            }

            Divider()

            SimpleTrendChartView(
                scope: $store.simpleTrendScope,
                snap: snap,
                hoveredDay: $hoveredDay,
                hoveredHour: $hoveredHour,
                height: 156,
                compact: false
            )
        }
        .card(padding: 20)
    }
}

struct SimpleTrendChartView: View {
    @Binding var scope: SimpleTrendScope
    let snap: DashboardSnapshot
    @Binding var hoveredDay: Date?
    @Binding var hoveredHour: Int?
    let height: CGFloat
    let compact: Bool

    private var days: [DailyPoint] {
        Array(snap.dailySeries.suffix(7))
    }

    private var activeReadout: String {
        if scope == .todayHourly {
            if let h = hoveredHour, (0..<snap.todayHourly.count).contains(h) {
                let bin = snap.todayHourly[h]
                return "\(bin.rangeLabel) · \(Formatters.tokens(bin.bucket.totalTokens)) Token"
            }
            if let peak = snap.todayHourly.max(by: { $0.bucket.totalTokens < $1.bucket.totalTokens }),
               peak.bucket.totalTokens > 0 {
                return "今日高峰 \(peak.rangeLabel) · \(Formatters.tokens(peak.bucket.totalTokens))"
            }
            return "今日暂无分时记录"
        } else {
            if let d = hoveredDay,
               let pt = days.first(where: { Formatters.calendarUTC8.isDate($0.date, inSameDayAs: d) }) {
                return "\(Formatters.monthDay.string(from: pt.date)) · \(Formatters.tokens(pt.bucket.totalTokens)) Token"
            }
            return "近 7 天共 \(Formatters.tokens(snap.last7Days.totalTokens)) Token"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 8 : 12) {
            HStack(spacing: 8) {
                Text("用量趋势")
                    .font(compact ? .system(size: 12, weight: .semibold) : .cardTitle)
                Text(activeReadout)
                    .font(.system(size: compact ? 11 : 12, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle((hoveredDay != nil || hoveredHour != nil) ? .primary : .secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                SlidingPicker(
                    title: "趋势范围",
                    selection: $scope,
                    options: SimpleTrendScope.allCases,
                    compact: true
                ) { $0.label }
            }

            if scope == .todayHourly {
                hourlyChart
            } else {
                dailyChart
            }
        }
        .onChange(of: scope) { _, _ in
            hoveredDay = nil
            hoveredHour = nil
        }
    }

    private var dailyChart: some View {
        Chart {
            ForEach(days) { d in
                let isHov = hoveredDay.map { Formatters.calendarUTC8.isDate($0, inSameDayAs: d.date) } ?? false
                BarMark(
                    x: .value("日期", d.date, unit: .day),
                    y: .value("Token", Double(d.bucket.totalTokens)),
                    width: .fixed(compact ? 24 : 36)
                )
                .foregroundStyle(isHov ? Palette.action : Palette.action.opacity(0.75))
                .cornerRadius(compact ? 2.5 : 4)
            }
        }
        .chartLegend(.hidden)
        .chartYAxis(compact ? .hidden : .automatic)
        .chartYAxis {
            if !compact {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                        .foregroundStyle(Color.primary.opacity(0.10))
                    AxisValueLabel {
                        if let v = value.as(Double.self) {
                            Text(Formatters.compactTokens(Int64(v)))
                                .font(.system(size: 10))
                                .monospacedDigit()
                        }
                    }
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: .stride(by: .day)) { value in
                AxisValueLabel {
                    if let d = value.as(Date.self) {
                        Text(compact ? Formatters.weekdayShort.string(from: d) : Formatters.monthDayShort.string(from: d))
                            .font(.system(size: 10))
                            .monospacedDigit()
                    }
                }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geo in
                Rectangle().fill(Color.clear).contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let loc):
                            guard let pf = proxy.plotFrame, !days.isEmpty else { return }
                            let rect = geo[pf]
                            guard rect.width > 0, rect.contains(loc) else { hoveredDay = nil; return }
                            let idx = max(0, min(days.count - 1, Int(floor(((loc.x - rect.minX) / rect.width) * CGFloat(days.count)))))
                            hoveredDay = days[idx].date
                        case .ended:
                            hoveredDay = nil
                        }
                    }
            }
        }
        .frame(height: height)
    }

    private var hourlyChart: some View {
        Chart {
            ForEach(snap.todayHourly) { h in
                let isHov = hoveredHour == h.hour
                BarMark(
                    x: .value("时", String(h.hour)),
                    y: .value("Token", Double(h.bucket.totalTokens)),
                    width: .ratio(0.68)
                )
                .foregroundStyle(isHov ? Palette.action : Palette.action.opacity(0.75))
                .cornerRadius(2)
            }
        }
        .chartLegend(.hidden)
        .chartYAxis(compact ? .hidden : .automatic)
        .chartYAxis {
            if !compact {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                        .foregroundStyle(Color.primary.opacity(0.10))
                    AxisValueLabel {
                        if let v = value.as(Double.self) {
                            Text(Formatters.compactTokens(Int64(v)))
                                .font(.system(size: 10))
                                .monospacedDigit()
                        }
                    }
                }
            }
        }
        .chartXAxis {
            AxisMarks { value in
                AxisValueLabel {
                    let h = value.as(String.self) ?? ""
                    let marks = compact ? ["0", "6", "12", "18"] : ["0", "3", "6", "9", "12", "15", "18", "21"]
                    Text(marks.contains(h) ? (compact ? "\(h)时" : "\(h):00") : "")
                        .font(.system(size: 10))
                        .monospacedDigit()
                }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geo in
                Rectangle().fill(Color.clear).contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let loc):
                            guard let pf = proxy.plotFrame else { return }
                            let rect = geo[pf]
                            guard rect.width > 0, rect.contains(loc) else { hoveredHour = nil; return }
                            let h = max(0, min(23, Int(floor(((loc.x - rect.minX) / rect.width) * 24.0))))
                            hoveredHour = h
                        case .ended:
                            hoveredHour = nil
                        }
                    }
            }
        }
        .frame(height: height)
    }
}

// MARK: - Section 3: Simple Concise List (Name, Usage, Recent Use -> Expand for Full Technical Details)

struct SimpleActivityListCard: View {
    @ObservedObject var store: UsageStore
    let snap: DashboardSnapshot
    @Binding var expandedRowIds: Set<String>
    var forceExpandFirst: Bool = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var visibleSessions: [SessionRow] {
        let nonAuto = snap.sessions.filter { !$0.isAutomated }
        let source = nonAuto.isEmpty ? snap.sessions : nonAuto
        return Array(source.prefix(10))
    }

    private var visibleProjects: [ProjectRow] {
        Array(snap.projects.sorted {
            if $0.lastUpdated != $1.lastUpdated { return $0.lastUpdated > $1.lastUpdated }
            return $0.totalTokens > $1.totalTokens
        }.prefix(10))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                SlidingPicker(
                    title: "列表类型",
                    selection: $store.simpleListKind,
                    options: SimpleListKind.allCases,
                    compact: true
                ) { $0.label }

                Text("点击任意项展开完整技术详情")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)

                Spacer(minLength: 4)

                Button {
                    store.viewMode = .pro
                    store.page = (store.simpleListKind == .sessions) ? .sessions : .projects
                } label: {
                    Text("查看全部 →")
                        .font(.system(size: 12))
                }
                .buttonStyle(.link)
            }

            // Clean 3-column header: 名称 | 用量 | 最近使用
            HStack(spacing: 12) {
                Text("名称")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 22)
                Text("用量")
                    .frame(width: 96, alignment: .trailing)
                Text("最近使用")
                    .frame(width: 96, alignment: .trailing)
            }
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)

            Divider()

            if store.simpleListKind == .sessions {
                let rows = visibleSessions
                if rows.isEmpty {
                    Text("近 30 天暂无会话记录")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 12)
                        .padding(.horizontal, 10)
                } else {
                    VStack(spacing: 4) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { idx, row in
                            let key = "s:\(row.id)"
                            let isExpanded = expandedRowIds.contains(key) || (forceExpandFirst && idx == 0)
                            SimpleExpandableSessionRow(
                                store: store,
                                row: row,
                                isExpanded: isExpanded,
                                compact: false
                            ) {
                                toggleRow(key)
                            }
                            if idx < rows.count - 1 {
                                Divider().opacity(0.45)
                            }
                        }
                    }
                }
            } else {
                let rows = visibleProjects
                if rows.isEmpty {
                    Text("近 30 天暂无项目记录")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 12)
                        .padding(.horizontal, 10)
                } else {
                    VStack(spacing: 4) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { idx, row in
                            let key = "p:\(row.id)"
                            let isExpanded = expandedRowIds.contains(key) || (forceExpandFirst && idx == 0)
                            SimpleExpandableProjectRow(
                                store: store,
                                row: row,
                                isExpanded: isExpanded,
                                compact: false
                            ) {
                                toggleRow(key)
                            }
                            if idx < rows.count - 1 {
                                Divider().opacity(0.45)
                            }
                        }
                    }
                }
            }
        }
        .card(padding: 18)
    }

    private func toggleRow(_ id: String) {
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.24)) {
            if expandedRowIds.contains(id) {
                expandedRowIds.remove(id)
            } else {
                expandedRowIds.insert(id)
            }
        }
    }
}

struct SimpleExpandableSessionRow: View {
    @ObservedObject var store: UsageStore
    let row: SessionRow
    let isExpanded: Bool
    let compact: Bool
    let onToggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: onToggle) {
                HStack(spacing: compact ? 8 : 12) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .frame(width: 10)

                    Dot(color: Palette.provider(row.provider), size: 7.5)

                    Text(row.title)
                        .font(.system(size: compact ? 12 : 13, weight: isExpanded ? .semibold : .regular))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Text("\(Formatters.tokens(row.totalTokens)) Token")
                        .font(.system(size: compact ? 11.5 : 12.5, weight: .medium))
                        .monospacedDigit()
                        .frame(width: compact ? 84 : 96, alignment: .trailing)

                    Text(Formatters.relative(row.updatedAt))
                        .font(.system(size: compact ? 11 : 12))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                        .frame(width: compact ? 72 : 96, alignment: .trailing)
                }
                .padding(.horizontal, compact ? 6 : 10)
                .padding(.vertical, compact ? 6 : 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(NavigationRowStyle(selected: isExpanded))
            .accessibilityLabel("\(row.title)，用量 \(Formatters.tokens(row.totalTokens)) Token，最近使用 \(Formatters.relative(row.updatedAt))")

            if isExpanded {
                sessionTechnicalDetails
                    .padding(.horizontal, compact ? 6 : 10)
                    .padding(.bottom, compact ? 6 : 8)
            }
        }
    }

    private var sessionTechnicalDetails: some View {
        let b = row.bucket
        let contextDesc: String = {
            if row.contextWindow > 0 {
                let pct = Int((row.peakContextRatio * 100).rounded())
                return "\(Formatters.tokens(row.peakContextTokens)) / \(Formatters.tokens(row.contextWindow)) (\(pct)%)"
            }
            return Formatters.tokens(row.peakContextTokens)
        }()
        let sourceDesc = (store.overview?.devices.count ?? 0) > 1
            ? "\(Palette.sourceName(row.sourceTag)) · \(row.deviceName)"
            : Palette.sourceName(row.sourceTag)
        let projectDesc = row.projectPath.isEmpty ? row.project : "\(row.project) (\(row.projectPath))"

        return VStack(alignment: .leading, spacing: 8) {
            if compact {
                VStack(alignment: .leading, spacing: 4) {
                    techKV("来源 / 模型", "\(sourceDesc) · \(row.primaryModel)")
                    techKV("所属项目", row.project)
                    if !row.gitBranch.isEmpty {
                        techKV("Git 分支", row.gitBranch)
                    }
                    techKV("调用 / 峰值上下文", "\(Formatters.integer(row.calls)) 次 · \(contextDesc)")
                    techKV("缓存命中率", "\(Formatters.percent(b.cacheHitRate))（读 \(Formatters.tokens(b.cacheRead)) · 新增 \(Formatters.tokens(b.uncachedInput))）")
                    techKV("输出 / 推理", b.reasoning > 0
                        ? "\(Formatters.tokens(b.output))（含推理 \(Formatters.tokens(b.reasoning))）"
                        : Formatters.tokens(b.output))
                }
            } else {
                Grid(alignment: .leading, horizontalSpacing: 22, verticalSpacing: 5) {
                    GridRow {
                        techKV("来源与设备", sourceDesc)
                        techKV("主要模型", row.primaryModel.isEmpty ? "—" : row.primaryModel)
                    }
                    GridRow {
                        techKV("所属项目", projectDesc)
                        techKV("Git 分支", row.gitBranch.isEmpty ? "—" : row.gitBranch)
                    }
                    GridRow {
                        techKV("调用与峰值上下文", "\(Formatters.integer(row.calls)) 次 · \(contextDesc)")
                        techKV("缓存命中率", "\(Formatters.percent(b.cacheHitRate))（预计净省 ≈\(Formatters.usd(b.cacheSavingsUSD))）")
                    }
                    GridRow {
                        let writePart = b.cacheWrite > 0 ? " · 缓存写 \(Formatters.tokens(b.cacheWrite))" : ""
                        techKV("输入细分", "新增 \(Formatters.tokens(b.uncachedInput)) · 缓存读 \(Formatters.tokens(b.cacheRead))\(writePart)")
                        let rsnPart = b.reasoning > 0 ? "（含推理 \(Formatters.tokens(b.reasoning))）" : ""
                        techKV("输出细分", "\(Formatters.tokens(b.output))\(rsnPart)")
                    }
                }
            }

            Divider().opacity(0.6)

            // Explicit cost estimate + calculation methodology
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(CostEstimateCopy.fullTitle)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text("≈" + Formatters.usd(b.estCostUSD))
                        .font(.system(size: 12, weight: .semibold))
                        .monospacedDigit()
                    if !compact {
                        CostEstimateInfoButton()
                    }
                    Spacer()
                    Button {
                        store.openSessionInProInspector(row)
                    } label: {
                        Text(compact ? "深度诊断 →" : "在专业视图查看上下文增长曲线 →")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .buttonStyle(.link)
                }
                Text("口径：按公开 API 单价对新增输入、缓存读写及含推理输出折算，订阅内调用不按此扣费。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(compact ? 10 : 12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.038)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.7))
    }

    private func techKV(_ key: String, _ value: String) -> some View {
        HStack(spacing: 6) {
            Text(key)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Text(value)
                .font(.system(size: 11, weight: .medium))
                .monospacedDigit()
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}

struct SimpleExpandableProjectRow: View {
    @ObservedObject var store: UsageStore
    let row: ProjectRow
    let isExpanded: Bool
    let compact: Bool
    let onToggle: () -> Void

    var body: some View {
        let recentText = row.lastUpdated == .distantPast ? "—" : Formatters.relative(row.lastUpdated)
        VStack(alignment: .leading, spacing: 6) {
            Button(action: onToggle) {
                HStack(spacing: compact ? 8 : 12) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .frame(width: 10)

                    Dot(color: Palette.provider(row.dominantProvider), size: 7.5)

                    Text(row.project)
                        .font(.system(size: compact ? 12 : 13, weight: isExpanded ? .semibold : .regular))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Text("\(Formatters.tokens(row.totalTokens)) Token")
                        .font(.system(size: compact ? 11.5 : 12.5, weight: .medium))
                        .monospacedDigit()
                        .frame(width: compact ? 84 : 96, alignment: .trailing)

                    Text(recentText)
                        .font(.system(size: compact ? 11 : 12))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                        .frame(width: compact ? 72 : 96, alignment: .trailing)
                }
                .padding(.horizontal, compact ? 6 : 10)
                .padding(.vertical, compact ? 6 : 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(NavigationRowStyle(selected: isExpanded))
            .accessibilityLabel("\(row.project)，用量 \(Formatters.tokens(row.totalTokens)) Token，最近使用 \(recentText)")

            if isExpanded {
                projectTechnicalDetails
                    .padding(.horizontal, compact ? 6 : 10)
                    .padding(.bottom, compact ? 6 : 8)
            }
        }
    }

    private var projectTechnicalDetails: some View {
        let b = row.bucket
        let provNames = row.providers.map(Palette.providerName).joined(separator: " + ")
        return VStack(alignment: .leading, spacing: 8) {
            Grid(alignment: .leading, horizontalSpacing: 22, verticalSpacing: 5) {
                GridRow {
                    techKV("项目路径", row.projectPath.isEmpty ? "—" : row.projectPath)
                    techKV("数据来源", provNames.isEmpty ? "—" : provNames)
                }
                GridRow {
                    techKV("会话与调用", "\(row.sessionCount) 个会话 · \(Formatters.integer(row.calls)) 次调用")
                    techKV("缓存命中率", "\(Formatters.percent(row.hitRate))（预计净省 ≈\(Formatters.usd(b.cacheSavingsUSD))）")
                }
                GridRow {
                    let writePart = b.cacheWrite > 0 ? " · 缓存写 \(Formatters.tokens(b.cacheWrite))" : ""
                    techKV("输入细分", "新增 \(Formatters.tokens(b.uncachedInput)) · 缓存读 \(Formatters.tokens(b.cacheRead))\(writePart)")
                    let rsnPart = b.reasoning > 0 ? "（含推理 \(Formatters.tokens(b.reasoning))）" : ""
                    techKV("输出细分", "\(Formatters.tokens(b.output))\(rsnPart)")
                }
            }

            Divider().opacity(0.6)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(CostEstimateCopy.fullTitle)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text("≈" + Formatters.usd(row.cost))
                        .font(.system(size: 12, weight: .semibold))
                        .monospacedDigit()
                    CostEstimateInfoButton()
                    Spacer()
                    Button {
                        store.openProjectInPro(row.project)
                    } label: {
                        Text("在专业视图查看项目会话 →")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .buttonStyle(.link)
                }
                Text("口径：按公开 API 单价对新增输入、缓存读写及含推理输出折算，订阅内调用不按此扣费。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.038)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.7))
    }

    private func techKV(_ key: String, _ value: String) -> some View {
        HStack(spacing: 6) {
            Text(key)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Text(value)
                .font(.system(size: 11, weight: .medium))
                .monospacedDigit()
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}

// MARK: - Simple Menu Bar Popover Content

struct SimplePopoverContent: View {
    @ObservedObject var store: UsageStore
    let snap: DashboardSnapshot
    @ViewState private var hoveredDay: Date?
    @ViewState private var hoveredHour: Int?
    @ViewState private var expandedSessionId: String?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var recentSessions: [SessionRow] {
        let nonAuto = snap.sessions.filter { !$0.isAutomated }
        let source = nonAuto.isEmpty ? snap.sessions : nonAuto
        return Array(source.prefix(4))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            // 1. Remaining Quotas & Reset Times
            SimpleQuotaSection(store: store, compact: true)

            // 2. Today Usage + One Simple Trend Chart
            VStack(alignment: .leading, spacing: 11) {
                HStack(alignment: .lastTextBaseline, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("今日用量")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            Text(Formatters.tokens(snap.today.totalTokens))
                                .font(.system(size: 28, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .rollingNumber(Double(snap.today.totalTokens))
                            Text("Token")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        CostEstimateBadge(compact: true)
                        Text("估算 ≈" + Formatters.usd(snap.today.estCostUSD))
                            .font(.system(size: 12, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .help(CostEstimateCopy.tooltip)
                    }
                }

                Divider().opacity(0.6)

                SimpleTrendChartView(
                    scope: $store.simpleTrendScope,
                    snap: snap,
                    hoveredDay: $hoveredDay,
                    hoveredHour: $hoveredHour,
                    height: 88,
                    compact: true
                )
            }
            .card(padding: 13)

            // 3. Concise Recent List (Name, Usage, Recent Use -> Expandable)
            if !recentSessions.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("最近使用")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("点击展开技术详情")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 4)

                    ForEach(recentSessions) { row in
                        let expanded = (expandedSessionId == row.id)
                        SimpleExpandableSessionRow(
                            store: store,
                            row: row,
                            isExpanded: expanded,
                            compact: true
                        ) {
                            withAnimation(reduceMotion ? nil : .smooth(duration: 0.22)) {
                                expandedSessionId = expanded ? nil : row.id
                            }
                        }
                    }
                }
            }
        }
    }
}
