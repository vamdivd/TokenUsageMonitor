import SwiftUI
import AppKit
import Charts

struct MenuBarLabel: View {
    @ObservedObject var store: UsageStore
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let statuses = store.quotaStatuses
        let title = store.menuBarTitle(statuses)
        func peak(_ pool: QuotaPool) -> Double {
            statuses.filter { $0.id.pool == pool && $0.reading.age == .fresh }
                .map(\.reading.window.usedPercent).max() ?? 0
        }
        return HStack(spacing: 4) {
            Image(nsImage: Self.makeGaugeIcon(store.monitoredPools.map(peak)))
            if !title.isEmpty {
                Text(title).monospacedDigit()
            }
        }
        .onAppear {
            store.openDashboardAction = { openWindow(id: "dashboard") }
            store.openSettingsAction = { openWindow(id: "settings-window") }
        }
    }

    private static let gaugeCacheLock = NSLock()
    private static var lastGaugeKey: [Int] = []
    private static var lastGaugeImage: NSImage?

    /// Draw one column per monitored pool, including quiet pools.
    static func makeGaugeIcon(_ levels: [Double]) -> NSImage {
        let quantized = levels.map { Int(min(100.0, max(0.0, $0)).rounded()) }
        gaugeCacheLock.lock()
        if let hit = lastGaugeImage, quantized == lastGaugeKey {
            gaugeCacheLock.unlock()
            return hit
        }
        gaugeCacheLock.unlock()

        let size = NSSize(width: CGFloat(levels.count) * 5.6 + 0.2, height: 14)
        let vals = quantized.map(Double.init)
        let hasWarning = (vals.max() ?? 0) >= 80.0

        let img = NSImage(size: size, flipped: false) { _ in
            let barW: CGFloat = 3.4
            let gap: CGFloat = 2.2
            let startX: CGFloat = 1.2
            let trackY: CGFloat = 1.5
            let trackH: CGFloat = 11.0

            for (idx, pct) in vals.enumerated() {
                let x = startX + CGFloat(idx) * (barW + gap)
                let trackRect = NSRect(x: x, y: trackY, width: barW, height: trackH)
                let trackColor = hasWarning
                    ? NSColor.labelColor.withAlphaComponent(0.24)
                    : NSColor.black.withAlphaComponent(0.26)
                trackColor.setFill()
                NSBezierPath(roundedRect: trackRect, xRadius: 1.4, yRadius: 1.4).fill()

                let fillH = max(2.2, trackH * CGFloat(pct / 100.0))
                let fillRect = NSRect(x: x, y: trackY, width: barW, height: fillH)
                let fillColor: NSColor = {
                    if !hasWarning { return NSColor.black }
                    if pct >= 90.0 { return NSColor.systemRed }
                    if pct >= 80.0 { return NSColor.systemOrange }
                    return NSColor.labelColor.withAlphaComponent(0.85)
                }()
                fillColor.setFill()
                NSBezierPath(roundedRect: fillRect, xRadius: 1.4, yRadius: 1.4).fill()
            }
            return true
        }
        img.isTemplate = !hasWarning
        gaugeCacheLock.lock()
        lastGaugeKey = quantized
        lastGaugeImage = img
        gaugeCacheLock.unlock()
        return img
    }
}

private struct PopoverWindowAccessor: NSViewRepresentable {
    let onResolve: (NSWindow?) -> Void

    final class ProbeView: NSView {
        var onResolve: ((NSWindow?) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onResolve?(window)
        }
    }

    func makeNSView(context: Context) -> ProbeView {
        let v = ProbeView()
        v.onResolve = onResolve
        return v
    }

    func updateNSView(_ nsView: ProbeView, context: Context) {
        nsView.onResolve = onResolve
        if let win = nsView.window {
            onResolve(win)
        }
    }
}

struct PopoverView: View {
    @ObservedObject var store: UsageStore
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var snap: DashboardSnapshot { store.overview ?? .placeholder }

    static let width: CGFloat = 420
    @ViewState private var usage = false
    @ViewState private var refreshAngle = 0.0
    @Environment(\.colorScheme) private var scheme

    init(store: UsageStore, usage: Bool = false) {
        self.store = store
        _usage = ViewState(initialValue: usage)
    }

    private var background: some View {
        let dark = scheme == .dark
        return LinearGradient(colors: dark
            ? [Color(red: 0.135, green: 0.141, blue: 0.164), Color(red: 0.044, green: 0.046, blue: 0.06)]
            : [Color(white: 0.98), Palette.canvas], startPoint: .top, endPoint: .bottom)
    }

    var body: some View {
        let maxHeight = max(380, (NSScreen.main?.visibleFrame.height ?? 850) - 48)
        VStack(spacing: 0) {
            ViewThatFits(in: .vertical) {
                content.fixedSize(horizontal: false, vertical: true)
                ScrollView { content }.frame(height: maxHeight - 52)
            }
            Divider()
            footer
        }
        .frame(width: Self.width)
        .frame(maxHeight: maxHeight)
        .fixedSize(horizontal: false, vertical: true)
        .background(background)
        .redacted(reason: store.overview == nil ? .placeholder : [])
        .environment(\.locale, Locale(identifier: "zh_CN"))
        .background(
            PopoverWindowAccessor { win in
                guard let win else { return }
                let cls = String(describing: type(of: win))
                let wid = win.identifier?.rawValue ?? ""
                if !cls.contains("StatusBarWindow") && !wid.hasPrefix("dashboard") && !wid.hasPrefix("settings") {
                    store.menuBarPopoverWindow = win
                }
            }
        )
        .onAppear {
            store.requestCodexQuota(.menu)
            store.openDashboardAction = { openWindow(id: "dashboard") }
            store.openSettingsAction = { openWindow(id: "settings-window") }
            store.dismissPopoverAction = { dismiss() }
        }
    }

    private var content: some View {
        let groups = store.quotaGroups
        return VStack(alignment: .leading, spacing: 11) {
            header
            if let update = store.availableUpdate {
                updateBanner(update)
            } else if let version = store.upgradedToastVersion {
                upgradedToastBanner(version)
            }
            if store.viewMode == .simple {
                SimplePopoverContent(store: store, snap: snap)
                    .revealPane(on: store.viewMode)
            } else {
                ProgressNotice(store: store, compact: true)
                VStack(spacing: 0) {
                    if usage || groups.isEmpty {
                        details(groups)
                    } else {
                        QuotaBoard(store: store, compact: true)
                    }
                }
                .revealPane(on: usage)
                if let hint = googleFailoverTip() {
                    Label(hint, systemImage: "arrow.triangle.branch")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, 13).padding(.vertical, 12)
    }

    private func details(_ groups: [QuotaGroup]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            hero
            if !groups.isEmpty {
                VStack(spacing: 10) {
                    Text("各周期已用额度").font(.callout.weight(.medium)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    ForEach(groups) { group in
                        if group.id != groups.first?.id { Divider() }
                        quotaPanel(group)
                    }
                }
                .card(padding: 14)
            }
            HStack {
                SlidingPicker(title: "用量详情", selection: $store.popoverPane,
                              options: PopoverPane.allCases) { $0.rawValue }
                Spacer(minLength: 6)
                switch store.popoverPane {
                case .trend:
                    Picker("趋势范围", selection: $store.popoverTrendScope) {
                        Text("今日分时").tag(PopoverTrendScope.todayHourly)
                        Text("近 7 天").tag(PopoverTrendScope.weekDaily)
                    }
                    .labelsHidden().pickerStyle(.menu).fixedSize().controlSize(.small)
                case .projects:
                    Picker("项目范围", selection: $store.popoverProjectScope) {
                        Text("今日").tag(PopoverProjectScope.today)
                        Text("近 30 天").tag(PopoverProjectScope.d30)
                    }
                    .labelsHidden().pickerStyle(.menu).fixedSize().controlSize(.small)
                case .sources:
                    Text("近 30 天").font(.callout).foregroundStyle(.secondary)
                }
            }
            VStack(spacing: 0) {
                switch store.popoverPane {
                case .trend: weekChart
                case .sources: sources
                case .projects: projects
                }
            }
            .frame(maxWidth: .infinity, minHeight: 126, alignment: .topLeading)
            .revealPane(on: store.popoverPane)
            .padding(.horizontal, 2)
        }
        .padding(.horizontal, 3)
    }

    private var header: some View {
        HStack(spacing: 6) {
            if store.viewMode == .simple {
                Text("Token 用量").font(.headline)
            } else if store.quotaGroups.isEmpty {
                Text("今日用量").font(.headline)
            } else {
                SlidingPicker(title: "菜单栏内容", selection: $usage,
                              options: [false, true]) { $0 ? "用量明细" : "剩余额度" }
            }
            Spacer(minLength: 0)
            if let overview = store.overview, overview.devices.count > 1 {
                Text("\(overview.devices.count) 台设备")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ViewModeSwitcher(store: store, compact: true)
            iconButton("arrow.clockwise", help: "刷新用量") { store.refreshAndSync() }
                .disabled(store.isRefreshing || store.isSyncingGist)
                .rotationEffect(.degrees(refreshAngle))
                .onChange(of: store.isRefreshing || store.isSyncingGist) { _, busy in
                    if busy && !reduceMotion {
                        withAnimation(.easeInOut(duration: 0.48)) { refreshAngle += 360 }
                    }
                }
            if store.viewMode == .pro {
                iconButton("clock.arrow.circlepath", help: "额度历史") {
                    store.openQuotaHistoryInPro()
                }
            }
        }
        .padding(.horizontal, 2)
    }

    private func updateBanner(_ upd: GitHubRelease) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.action)
                VStack(alignment: .leading, spacing: 1) {
                    Text("v\(upd.version) 已就绪")
                        .font(.system(size: 12, weight: .semibold))
                    if store.isUpdatingApp || store.isCheckingUpdate {
                        Text(store.updateStatusText)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else {
                        Text("安装包已下载并通过校验")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                Button(store.isUpdatingApp ? "正在安装…" : "重启安装") {
                    store.installAvailableUpdate()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(store.isUpdatingApp || store.isCheckingUpdate)
            }
            if store.updateStatusIsError && !store.updateStatusText.isEmpty {
                Text(store.updateStatusText)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color(nsColor: .systemRed))
                    .lineLimit(2)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Palette.action.opacity(0.10))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Palette.action.opacity(0.24), lineWidth: 1)
        )
    }

    private func upgradedToastBanner(_ ver: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 12.5))
                .foregroundStyle(Color(nsColor: .systemGreen))
            Text("已顺利升级至 v\(ver)")
                .font(.system(size: 11.5, weight: .medium))
            Spacer()
            Button {
                store.dismissUpgradedToast()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(nsColor: .systemGreen).opacity(0.10))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color(nsColor: .systemGreen).opacity(0.24), lineWidth: 1)
        )
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(Formatters.tokens(snap.today.totalTokens)).font(.hero).monospacedDigit()
                    .rollingNumber(Double(snap.today.totalTokens))
                Text("Token").font(.body.weight(.medium)).foregroundStyle(.secondary)
            }
            .help("\(Formatters.integer(Int(snap.today.totalTokens))) Token")
            HStack(spacing: 12) {
                stat(Formatters.integer(snap.today.calls), "调用次数", Double(snap.today.calls))
                Divider().frame(height: 27)
                stat(Formatters.percent(snap.today.cacheHitRate), "缓存命中率", snap.today.cacheHitRate)
                Divider().frame(height: 27)
                stat("≈" + Formatters.usd(snap.today.estCostUSD), "成本估算(非账单)", snap.today.estCostUSD)
                    .help(CostEstimateCopy.tooltip)
            }
        }
        .padding(.horizontal, 3)
    }

    private func quotaPanel(_ group: QuotaGroup) -> some View {
        let plan = group.rate.planType
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Dot(color: group.pool.tint, size: 7)
                Text(group.pool.name).font(.headline)
                if !plan.isEmpty && plan.lowercased() != "unknown" {
                    Text(plan.uppercased()).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                }
                Spacer()
                if let fast = store.quotaStatuses.first(where: { $0.id.pool == group.pool && $0.fast }) {
                    Text(fast.id.period.tag + " 消耗偏快").font(.caption).foregroundStyle(.orange)
                }
            }
            ForEach(group.windows) { item in
                if item.age() == .fresh {
                    windowButton(item, pool: group.pool)
                } else {
                    QuotaWaitingRow(store: store, item: item, pool: group.pool, compact: true)
                }
            }
            if let qe = group.primary, group.pool == .codex, let rem = qe.remainingEstimatedTokens,
               group.windows.first(where: { $0.id == group.rate.primary?.windowMinutes })?.age() == .fresh {
                HStack(spacing: 4) {
                    Text("\(group.rate.primary?.windowLabel ?? "本轮")预计剩余 \(Formatters.tokens(rem)) Token")
                    if let turns = qe.estimatedRemainingTurns { Text("· \(Formatters.turns(turns))") }
                }
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                .help("本机 \(Formatters.tokens(qe.localExactTokens)) · 同步 \(Formatters.tokens(qe.syncedPeersExactTokens))")
            }
        }
    }

    private func windowButton(_ item: QuotaGroup.Window, pool: QuotaPool) -> some View {
        let window = item.value, qe = item.estimate
        let cycle = QuotaHistory.current(in: store.quotaCycles, pool: pool, window: window)
        let total = cycle?.recordedTokens ?? ((qe?.localExactTokens ?? 0) + (qe?.syncedPeersExactTokens ?? 0))
        let pct = window.effectiveUsedPercent()
        let color = Palette.quota(pct, base: pool.tint)
        let displayTotal = total > 0 && !window.isIdleFull()
        let full = displayTotal ? "已记录 \(Formatters.integer(Int(total))) Token" : "暂无用量记录"
        let remaining = qe?.remainingEstimatedTokens.map { "\n预计剩余 \(Formatters.tokens($0)) Token" } ?? ""
        return Button {
            store.showQuota(pool, window: window, openWindow: true)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(window.limitTitle).font(.system(size: 12, weight: .medium))
                    if displayTotal {
                        Text("\(Formatters.tokens(total)) Token")
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .rollingNumber(Double(total))
                            .layoutPriority(1)
                    } else if window.isIdleFull(), let rem = qe?.remainingEstimatedTokens {
                        Text("≈\(Formatters.tokens(rem)) Token").font(.callout)
                    }
                    Spacer(minLength: 0)
                    Text(window.shortCountdownText()).font(.caption).foregroundStyle(.secondary)
                    Text(Formatters.percent(pct, digits: 0))
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .rollingNumber(pct)
                        .foregroundStyle(.primary)
                        .frame(width: 38, alignment: .trailing)
                }
                .lineLimit(1).minimumScaleFactor(0.84).monospacedDigit()
                SplitQuotaBar(totalPercent: pct, localPercent: qe?.tokensPerPercent == nil ? nil : qe?.localUsedPercent,
                              syncedPeersPercent: qe?.syncedPeersUsedPercent ?? 0, color: color, height: 5)
            }
            .padding(.vertical, 4)
            .padding(.horizontal, 5)
        }
        .buttonStyle(NavigationRowStyle())
        .padding(.horizontal, -5)
        .help("\(full)\(remaining)\n\(resetLine(window)) · 查看额度历史")
        .accessibilityLabel("\(pool.name)，\(window.limitTitle)，\(full)，已用 \(Formatters.percent(pct))，\(window.shortCountdownText())")
    }

    private func googleFailoverTip() -> String? {
        let statuses = store.quotaStatuses
        func peak(_ pool: QuotaPool) -> Double? {
            let values = statuses.filter { $0.id.pool == pool }
            guard values.allSatisfy({ $0.reading.age == .fresh }) else { return nil }
            return values.map(\.reading.window.usedPercent).max()
        }
        guard let gPeak = peak(.gemini), let pPeak = peak(.partner) else { return nil }
        if pPeak >= 85 && gPeak <= 55 {
            return "Claude & GPT 接近上限，Gemini 还剩 \(Int((100 - gPeak).rounded()))%"
        }
        if gPeak >= 85 && pPeak <= 45 {
            return "Gemini 接近上限，Claude & GPT 还剩 \(Int((100 - pPeak).rounded()))%"
        }
        return nil
    }

    private func resetLine(_ w: RateLimitWindowInfo) -> String {
        guard let r = w.resetsAt, r > Date() else { return w.shortCountdownText() }
        return "\(w.shortCountdownText()) · \(Formatters.monthDayShort.string(from: r)) \(Formatters.timeOnly.string(from: r))"
    }

    private var weekChart: some View {
        let isHourly = store.popoverTrendScope == .todayHourly
        let days = Array(snap.dailySeries.suffix(7))
        let activeDayPt = (store.popoverPinnedDay ?? store.popoverLatchedDay).flatMap { sel in
            days.first { Formatters.calendarUTC8.isDate($0.date, inSameDayAs: sel) }
        }
        let activeHrBin: HourBin? = {
            guard let hr = store.popoverPinnedHour ?? store.popoverLatchedHour, (0..<snap.todayHourly.count).contains(hr) else { return nil }
            return snap.todayHourly[hr]
        }()
        let peakHr = snap.todayHourly.max(by: { $0.total < $1.total })

        let headerValue: String = {
            if isHourly {
                if let hb = activeHrBin, (store.popoverPinnedHour != nil || hb.total > 0) {
                    return "\(hb.rangeLabel) · \(Formatters.tokens(hb.total))"
                }
                if let pk = peakHr, pk.total > 0 {
                    return "高峰 \(pk.hourLabel) · \(Formatters.tokens(pk.total))"
                }
                return Formatters.tokens(snap.today.totalTokens)
            } else {
                return activeDayPt.map { "\(Formatters.monthDay.string(from: $0.date)) · \(Formatters.tokens($0.bucket.totalTokens))" }
                    ?? Formatters.tokens(snap.last7Days.totalTokens)
            }
        }()

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                sectionLabel(isHourly ? "每小时用量" : "每日用量")
                Spacer(minLength: 4)
                if (isHourly && store.popoverPinnedHour != nil) || (!isHourly && store.popoverPinnedDay != nil) {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 8.5))
                        .foregroundStyle(Palette.action)
                }

                Text(headerValue)
                    .font(.system(size: 11.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle((isHourly ? activeHrBin != nil : activeDayPt != nil) ? .primary : .secondary)
                    .lineLimit(1)

                if isHourly, let hb = activeHrBin, hb.bucket.calls > 0 {
                    Button("明细 →") {
                        store.openDashboardAndDrillToHour(hb.hour)
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 11, weight: .semibold))
                } else if !isHourly, let sel = activeDayPt, sel.bucket.calls > 0 {
                    Button("明细 →") {
                        store.openDashboardAndDrillToDay(sel.date)
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 11, weight: .semibold))
                }
            }

            if isHourly {
                let showClaude = snap.todayHourly.contains { $0.claudeTokens > 0 }
                let showGeminiCLI = snap.todayHourly.contains { $0.geminiCLITokens > 0 }
                Chart {
                    ForEach(snap.todayHourly) { h in
                        let isHighlighted = (activeHrBin?.hour == h.hour) || (store.popoverPinnedHour == h.hour)
                        let op = (store.popoverPinnedHour != nil && !isHighlighted) ? 0.5 : 1.0
                        BarMark(x: .value("时", String(h.hour)), y: .value("Token", Double(h.codexTokens)), width: .ratio(0.70))
                            .foregroundStyle(by: .value("来源", "Codex"))
                            .opacity(op)
                            .cornerRadius(1.5)
                        BarMark(x: .value("时", String(h.hour)), y: .value("Token", Double(h.agyTokens)), width: .ratio(0.70))
                            .foregroundStyle(by: .value("来源", "Antigravity"))
                            .opacity(op)
                            .cornerRadius(1.5)
                        if showClaude {
                            BarMark(x: .value("时", String(h.hour)), y: .value("Token", Double(h.claudeTokens)), width: .ratio(0.70))
                                .foregroundStyle(by: .value("来源", "Claude Code"))
                                .opacity(op)
                                .cornerRadius(1.5)
                        }
                        if showGeminiCLI {
                            BarMark(x: .value("时", String(h.hour)), y: .value("Token", Double(h.geminiCLITokens)), width: .ratio(0.70))
                                .foregroundStyle(by: .value("来源", "Gemini CLI"))
                                .opacity(op)
                                .cornerRadius(1.5)
                        }
                    }
                }
                .chartForegroundStyleScale(domain: Palette.providerDomain, range: Palette.providerRange)
                .chartLegend(.hidden)
                .chartYAxis(.hidden)
                .chartXAxis {
                    AxisMarks { value in
                        AxisValueLabel {
                            let h = value.as(String.self) ?? ""
                            Text(["0", "6", "12", "18"].contains(h) ? "\(h)时" : "")
                                .font(.system(size: 9.5))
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
                                    guard rect.width > 0, rect.contains(loc) else { store.onPopoverPlotHoverEnded(); return }
                                    let h = max(0, min(23, Int(floor(((loc.x - rect.minX) / rect.width) * 24.0))))
                                    store.updatePopoverHoverHour(h, location: loc, bins: snap.todayHourly)
                                case .ended:
                                    store.onPopoverPlotHoverEnded()
                                }
                            }
                            .gesture(
                                SpatialTapGesture().onEnded { val in
                                    guard let pf = proxy.plotFrame else { return }
                                    let rect = geo[pf]
                                    guard rect.width > 0, rect.contains(val.location) else {
                                        store.popoverPinnedHour = nil
                                        store.popoverLatchedHour = nil
                                        return
                                    }
                                    let h = max(0, min(23, Int(floor(((val.location.x - rect.minX) / rect.width) * 24.0))))
                                    let bin = snap.todayHourly[h]
                                    if store.popoverPinnedHour == h && bin.bucket.calls > 0 {
                                        store.openDashboardAndDrillToHour(h)
                                    } else if bin.bucket.calls > 0 {
                                        store.popoverPinnedHour = h
                                        store.popoverLatchedHour = h
                                    } else {
                                        store.popoverPinnedHour = nil
                                        store.popoverLatchedHour = nil
                                    }
                                }
                            )
                    }
                }
                .frame(height: 98)
            } else {
                let showClaude = days.contains { $0.claudeTokens > 0 }
                let showGeminiCLI = days.contains { $0.geminiCLITokens > 0 }
                Chart {
                    ForEach(days) { d in
                        let isSel = (store.popoverPinnedDay.map { Formatters.calendarUTC8.isDate($0, inSameDayAs: d.date) } ?? false)
                            || (activeDayPt.map { Formatters.calendarUTC8.isDate($0.date, inSameDayAs: d.date) } ?? false)
                        let op = (store.popoverPinnedDay != nil && !isSel) ? 0.5 : 1.0
                        BarMark(x: .value("日期", d.date, unit: .day), y: .value("Token", Double(d.codexTokens)), width: .fixed(24))
                            .foregroundStyle(by: .value("来源", "Codex"))
                            .opacity(op)
                            .cornerRadius(2)
                        BarMark(x: .value("日期", d.date, unit: .day), y: .value("Token", Double(d.agyTokens)), width: .fixed(24))
                            .foregroundStyle(by: .value("来源", "Antigravity"))
                            .opacity(op)
                            .cornerRadius(2)
                        if showClaude {
                            BarMark(x: .value("日期", d.date, unit: .day), y: .value("Token", Double(d.claudeTokens)), width: .fixed(24))
                                .foregroundStyle(by: .value("来源", "Claude Code"))
                                .opacity(op)
                                .cornerRadius(2)
                        }
                        if showGeminiCLI {
                            BarMark(x: .value("日期", d.date, unit: .day), y: .value("Token", Double(d.geminiCLITokens)), width: .fixed(24))
                                .foregroundStyle(by: .value("来源", "Gemini CLI"))
                                .opacity(op)
                                .cornerRadius(2)
                        }
                    }
                }
                .chartForegroundStyleScale(domain: Palette.providerDomain, range: Palette.providerRange)
                .chartLegend(.hidden)
                .chartYAxis(.hidden)
                .chartXAxis {
                    AxisMarks(values: .stride(by: .day)) { value in
                        AxisValueLabel {
                            if let d = value.as(Date.self) {
                                Text(Formatters.weekdayShort.string(from: d))
                                    .font(.system(size: 10))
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
                                    guard rect.width > 0, rect.contains(loc) else { store.onPopoverPlotHoverEnded(); return }
                                    let idx = max(0, min(days.count - 1, Int(floor(((loc.x - rect.minX) / rect.width) * CGFloat(days.count)))))
                                    store.updatePopoverHoverDay(days[idx].date, location: loc, days: days)
                                case .ended:
                                    store.onPopoverPlotHoverEnded()
                                }
                            }
                            .gesture(
                                SpatialTapGesture().onEnded { val in
                                    guard let pf = proxy.plotFrame, !days.isEmpty else { return }
                                    let rect = geo[pf]
                                    guard rect.width > 0, rect.contains(val.location) else {
                                        store.popoverPinnedDay = nil
                                        store.popoverLatchedDay = nil
                                        return
                                    }
                                    let idx = max(0, min(days.count - 1, Int(floor(((val.location.x - rect.minX) / rect.width) * CGFloat(days.count)))))
                                    let pt = days[idx]
                                    let alreadyPinned = store.popoverPinnedDay.map { Formatters.calendarUTC8.isDate($0, inSameDayAs: pt.date) } ?? false
                                    if alreadyPinned && pt.bucket.calls > 0 {
                                        store.openDashboardAndDrillToDay(pt.date)
                                    } else if pt.bucket.calls > 0 {
                                        store.popoverPinnedDay = pt.date
                                        store.popoverLatchedDay = pt.date
                                    } else {
                                        store.popoverPinnedDay = nil
                                        store.popoverLatchedDay = nil
                                    }
                                }
                            )
                    }
                }
                .frame(height: 98)
            }
        }
        .onHover { inside in
            if !inside {
                store.clearUnpinnedPopoverHover()
            }
        }
    }

    private var sources: some View {
        let cx = snap.codexBucket.totalTokens
        let ag = snap.agyBucket.totalTokens
        let cl = snap.claudeBucket.totalTokens
        let gm = snap.geminiCLIBucket.totalTokens
        let total = max(1, cx + ag + cl + gm)
        var entries: [(name: String, color: Color, tokens: Int64)] = [
            ("OpenAI · Codex", Palette.codex, cx),
            ("Google · Antigravity", Palette.agy, ag)
        ]
        if cl > 0 || snap.claudeSessionCount > 0 {
            entries.append(("Anthropic · Claude Code", Palette.claude, cl))
        }
        if gm > 0 || snap.geminiCLISessionCount > 0 {
            entries.append(("Google · Gemini CLI", Palette.geminiCLI, gm))
        }
        let nonZeroCount = entries.filter { $0.tokens > 0 }.count
        return VStack(alignment: .leading, spacing: entries.count > 2 ? 8 : 10) {
            sectionLabel("用量占比")
            GeometryReader { geo in
                let gaps = CGFloat(max(0, nonZeroCount - 1)) * 2.0
                let usable = max(1, geo.size.width - gaps)
                HStack(spacing: 2) {
                    if nonZeroCount == 0 {
                        Capsule().fill(Color.primary.opacity(0.08))
                    } else {
                        ForEach(entries.filter { $0.tokens > 0 }, id: \.name) { item in
                            Capsule().fill(item.color)
                                .frame(width: max(2, usable * CGFloat(item.tokens) / CGFloat(total)))
                        }
                    }
                }
                .animation(reduceMotion ? nil : MonitorMotion.measure, value: entries.map(\.tokens))
            }
            .frame(height: 6)
            ForEach(entries, id: \.name) { item in
                sourceRow(item.name, item.color, item.tokens, Double(item.tokens) / Double(total))
            }
        }
    }

    private func sourceRow(_ name: String, _ color: Color, _ tokens: Int64, _ share: Double) -> some View {
        HStack(spacing: 8) {
            Dot(color: color)
            Text(name).font(.system(size: 12))
            Spacer()
            Text(Formatters.tokens(tokens))
                .font(.system(size: 12, weight: .medium))
                .monospacedDigit()
                .rollingNumber(Double(tokens))
            Text(Formatters.percent(share * 100))
                .font(.system(size: 12))
                .monospacedDigit()
                .rollingNumber(share)
                .foregroundStyle(.secondary)
                .frame(width: 46, alignment: .trailing)
        }
    }

    private var projects: some View {
        let isToday = store.popoverProjectScope == .today
        let activeList = isToday ? snap.todayProjects : snap.projects
        let top = Array(activeList.prefix(4))
        let maxTok = Double(max(1, top.first?.totalTokens ?? 1))
        return VStack(alignment: .leading, spacing: 10) {
            sectionLabel("活跃项目")
            if top.isEmpty {
                HStack {
                    Text(isToday ? "今日暂无项目调用" : "暂无项目数据")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.tertiary)
                    Spacer()
                    if isToday && !snap.projects.isEmpty {
                        Button("看近30天") { store.popoverProjectScope = .d30 }
                            .buttonStyle(.link)
                            .font(.system(size: 11))
                    }
                }
                .padding(.vertical, 2)
            } else {
                ForEach(top) { p in
                    Button {
                        store.openDashboardAndDrillToProject(p.project, todayOnly: isToday)
                    } label: {
                        HStack(spacing: 8) {
                            Text(p.project)
                                .font(.system(size: 12))
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Spacer(minLength: 6)
                            InlineBar(ratio: Double(p.totalTokens) / maxTok, color: Palette.provider(p.dominantProvider).opacity(0.85))
                                .frame(width: 52)
                            Text(Formatters.tokens(p.totalTokens))
                                .font(.system(size: 12, weight: .medium))
                                .monospacedDigit()
                                .rollingNumber(Double(p.totalTokens))
                                .frame(width: 50, alignment: .trailing)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(NavigationRowStyle())
                }
                .animation(reduceMotion ? nil : .smooth(duration: 0.28), value: top.map(\.id))
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if store.viewMode == .simple {
                CostEstimateInfoButton(labelText: "成本估算口径")
            } else if !usage && !store.quotaGroups.isEmpty {
                Button { usage = true } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "chart.bar.fill")
                        Text("今日")
                        Text(Formatters.tokens(snap.today.totalTokens) + " Token")
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                            .monospacedDigit().foregroundStyle(.primary)
                            .rollingNumber(Double(snap.today.totalTokens))
                    }
                    .padding(.vertical, 5)
                }
                .buttonStyle(NavigationRowStyle())
                .help("查看今日用量、各周期 Token 和趋势")
            }
            Spacer()
            Button {
                store.openDashboard()
            } label: {
                Label("打开主窗口", systemImage: "macwindow")
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.accentColor)
            .help("打开主窗口 (⌥⌘T)")
            iconButton("gearshape", help: "设置（Command + 逗号）") { store.openSettingsFrontmost() }
            Button("退出") { NSApp.terminate(nil) }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
        }
        .font(.callout.weight(.medium))
        .padding(.horizontal, 17)
        .frame(height: 43)
    }

    // MARK: Helpers

    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
    }

    private func stat(_ value: String, _ label: String, _ number: Double) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.system(size: 16, weight: .semibold, design: .rounded))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
                .rollingNumber(number)
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func iconButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .frame(width: 27, height: 27)
                .contentShape(Rectangle())
        }
        .buttonStyle(NavigationRowStyle(pressedScale: 0.90))
        .foregroundStyle(.secondary)
        .accessibilityLabel(help)
        .help(help)
    }
}
