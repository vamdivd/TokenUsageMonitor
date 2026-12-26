import SwiftUI
import AppKit
import Charts

struct MenuBarLabel: View {
    @ObservedObject var store: UsageStore
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let title = store.menuBarTitle
        let ov = store.overview
        let oa = ov?.rateLimit?.peakEffectiveUsedPercent() ?? 0
        let gm = ov?.agyRateLimit?.peakEffectiveUsedPercent() ?? 0
        let cl = ov?.agyPartnerRateLimit?.peakEffectiveUsedPercent() ?? 0
        HStack(spacing: 4) {
            Image(nsImage: Self.makeGaugeIcon(p1: oa, p2: gm, p3: cl))
            if !title.isEmpty {
                Text(title).monospacedDigit()
            }
        }
        .onAppear {
            store.openDashboardAction = { openWindow(id: "dashboard") }
            store.openSettingsAction = { openWindow(id: "settings-window") }
        }
    }

    /// Crisp 3-bar status bar gauge (OpenAI / Gemini / Claude&GPT): monochrome template when normal, highlights hot bars >=80% in amber/red.
    static func makeGaugeIcon(p1: Double, p2: Double, p3: Double) -> NSImage {
        let size = NSSize(width: 17, height: 14)
        let vals = [p1, p2, p3].map { min(100.0, max(0.0, $0)) }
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

    private var snap: DashboardSnapshot { store.overview ?? .placeholder }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 16)
                .padding(.top, 14)

            if let upd = store.availableUpdate {
                updateBanner(upd)
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
            } else if let upgradedVer = store.upgradedToastVersion {
                upgradedToastBanner(upgradedVer)
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
            }

            hero
                .padding(.horizontal, 16)
                .padding(.top, 10)

            let hasOpenAI = snap.rateLimit?.primary != nil
            let hasGoogle = snap.agyRateLimit?.primary != nil || snap.agyPartnerRateLimit?.primary != nil
            if hasOpenAI || hasGoogle {
                VStack(alignment: .leading, spacing: 13) {
                    if let rl = snap.rateLimit, let w = rl.primary {
                        popoverOpenAISection(rl: rl, w: w, qe: snap.quotaEstimate)
                    }
                    if hasOpenAI && hasGoogle {
                        Divider().opacity(0.45)
                    }
                    if hasGoogle {
                        popoverGoogleSection(
                            geminiRL: snap.agyRateLimit,
                            gemini5hQE: snap.agyQuotaEstimate,
                            geminiWeekQE: snap.agyWeeklyQuotaEstimate,
                            partnerRL: snap.agyPartnerRateLimit,
                            partner5hQE: snap.agyPartnerQuotaEstimate,
                            partnerWeekQE: snap.agyPartnerWeeklyEstimate
                        )
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 14)
            }

            divider

            weekChart
                .padding(.horizontal, 16)

            divider

            sources
                .padding(.horizontal, 16)

            divider

            projects
                .padding(.horizontal, 16)
                .padding(.bottom, 14)

            footer
        }
        .frame(width: 340)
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
            store.openDashboardAction = { openWindow(id: "dashboard") }
            store.openSettingsAction = { openWindow(id: "settings-window") }
            store.dismissPopoverAction = { dismiss() }
        }
    }

    private var divider: some View {
        Divider().padding(.horizontal, 16).padding(.vertical, 14)
    }

    // MARK: Sections

    private var header: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text("今日用量")
                    .font(.system(size: 13, weight: .semibold))
                Text(store.overview.map { ov in
                    let devInfo = ov.devices.count > 1 ? " · \(ov.devices.count) 台设备" : ""
                    return "更新于 \(Formatters.timeOnly.string(from: ov.generatedAt))\(devInfo)"
                } ?? "正在读取…")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            iconButton("arrow.clockwise", help: "刷新") {
                store.refresh(force: false)
                if store.gistSyncEnabled { store.syncGistNow(silent: true) }
            }
                .rotationEffect(.degrees(store.isRefreshing ? 180 : 0))
                .animation(.easeInOut(duration: 0.4), value: store.isRefreshing)
            iconButton("clock.arrow.circlepath", help: "额度历史 · 对比每轮可用 Token") {
                store.page = .quotaHistory
                store.openDashboard()
            }
            iconButton("macwindow", help: "打开面板") { store.openDashboard() }
        }
    }

    private func updateBanner(_ upd: ReleaseManifest) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.codex)
                VStack(alignment: .leading, spacing: 1) {
                    Text("发现新版本 v\(upd.version)")
                        .font(.system(size: 12, weight: .semibold))
                    if store.isUpdatingApp && !store.updateStatusText.isEmpty {
                        Text(store.updateStatusText)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else if let notes = upd.notes, !notes.isEmpty {
                        Text(notes)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                Button(store.isUpdatingApp ? "升级中…" : "一键升级") {
                    store.installAvailableUpdate()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(store.isUpdatingApp)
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
                .fill(Palette.codex.opacity(0.10))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Palette.codex.opacity(0.24), lineWidth: 1)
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
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(Formatters.tokens(snap.today.totalTokens))
                    .font(.hero)
                    .monospacedDigit()
                Text("tokens")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 24) {
                stat(Formatters.usd(snap.today.estCostUSD), "等效成本")
                stat(Formatters.percent(snap.today.cacheHitRate), "缓存命中")
                stat(Formatters.integer(snap.today.calls), "次调用")
            }
        }
    }

    private func companyHeaderRow(company: String, product: String, dotColor: Color, plan: String) -> some View {
        HStack(spacing: 6) {
            Dot(color: dotColor, size: 7)
            Text(company)
                .font(.system(size: 12.5, weight: .semibold))
            Text(product)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Text(plan.uppercased())
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.15)))
            Spacer()
            Text("多机共享")
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
        }
    }

    private func popoverNestedBlock<Content: View>(accentColor: Color, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            content()
        }
        .padding(.leading, 11)
        .overlay(alignment: .leading) {
            Capsule()
                .fill(accentColor.opacity(0.6))
                .frame(width: 2)
                .padding(.vertical, 1)
        }
        .padding(.leading, 3)
    }

    private func codexWindowLine(_ window: RateLimitWindowInfo) -> some View {
        let cycle = QuotaHistory.current(in: store.quotaCycles, pool: .codex, window: window)
        let used = window.effectiveUsedPercent()
        return HStack(spacing: 6) {
            Text(window.limitTitle)
                .font(.system(size: 11.5, weight: .medium))
            if let cycle, cycle.recordedTokens > 0 {
                Button {
                    store.historyPool = cycle.pool
                    store.historyPeriod = cycle.period
                    store.selectedCycleID = cycle.id
                    store.page = .quotaHistory
                    store.openDashboard()
                } label: {
                    Text("\(Formatters.tokens(cycle.recordedTokens)) Token")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Palette.codex)
                        .monospacedDigit()
                }
                .buttonStyle(.plain)
                .help("本轮已记录 \(Formatters.integer(Int(cycle.recordedTokens))) Token · 查看本轮详情和上轮对比")
                .layoutPriority(1)
            }
            Text("· \(cycle == nil ? resetLine(window) : window.shortCountdownText())")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .help(resetLine(window))
            Spacer(minLength: 2)
            Text(Formatters.percent(used, digits: 0))
                .font(.system(size: 12.5, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(Palette.quota(used, base: Palette.codex))
                .layoutPriority(1)
        }
        .lineLimit(1)
    }

    private func popoverOpenAISection(
        rl: RateLimitSnapshot,
        w: RateLimitWindowInfo,
        qe: QuotaTokenEstimate?
    ) -> some View {
        let pct = w.effectiveUsedPercent()
        let tint = Palette.quota(pct, base: Palette.codex)
        return VStack(alignment: .leading, spacing: 8) {
            companyHeaderRow(company: "OpenAI", product: "Codex", dotColor: Palette.codex, plan: rl.planType)

            popoverNestedBlock(accentColor: tint) {
                if let secondary = rl.secondary {
                    codexWindowLine(secondary)
                    InlineBar(ratio: secondary.effectiveUsedPercent() / 100,
                              color: Palette.quota(secondary.effectiveUsedPercent()), height: 5.5)
                }
                codexWindowLine(w)
                SplitQuotaBar(
                    totalPercent: pct,
                    localPercent: qe?.tokensPerPercent == nil ? nil : qe?.localUsedPercent,
                    syncedPeersPercent: qe?.syncedPeersUsedPercent ?? 0,
                    color: tint,
                    height: 5.5
                )
                if let qe, let otherTok = qe.otherEstimatedTokens {
                    let hasPace = w.weeklyPace() != nil
                    HStack(spacing: 8) {
                        HStack(spacing: 4) {
                            Dot(color: tint, size: 5.5)
                            Text("本机 \(Formatters.tokens(qe.localExactTokens))")
                        }
                        if qe.syncedPeersExactTokens > 0 {
                            HStack(spacing: 4) {
                                Dot(color: tint.opacity(0.62), size: 5.5)
                                Text("同步 \(Formatters.tokens(qe.syncedPeersExactTokens))")
                            }
                        }
                        if (qe.otherUsedPercent >= 1.0 && (!hasPace || qe.syncedPeersExactTokens == 0)) || qe.syncedPeersExactTokens == 0 {
                            HStack(spacing: 4) {
                                Dot(color: tint.opacity(0.28), size: 5.5)
                                Text("\(qe.syncedPeersExactTokens > 0 ? "未同步" : "其他") ≈\(Formatters.tokens(otherTok))")
                            }
                        }
                        Spacer(minLength: 4)
                        if let pace = w.weeklyPace() {
                            Text(pace.shortBadgeText)
                                .foregroundStyle(Palette.pace(pace.level))
                        } else if qe.syncedPeersExactTokens == 0, let rem = qe.remainingEstimatedTokens {
                            Text("剩 ≈\(Formatters.tokens(rem))")
                        }
                    }
                    .font(.system(size: 10.5))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                } else if let qe, qe.localExactTokens + qe.syncedPeersExactTokens > 0 {
                    Text("额度样本不足，暂不估算剩余 Token")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func popoverGoogleSection(
        geminiRL: RateLimitSnapshot?,
        gemini5hQE: QuotaTokenEstimate?,
        geminiWeekQE: QuotaTokenEstimate?,
        partnerRL: RateLimitSnapshot?,
        partner5hQE: QuotaTokenEstimate?,
        partnerWeekQE: QuotaTokenEstimate?
    ) -> some View {
        let plan = geminiRL?.planType ?? partnerRL?.planType ?? "Pro"
        return VStack(alignment: .leading, spacing: 9) {
            companyHeaderRow(company: "Google", product: "Antigravity", dotColor: Palette.agy, plan: plan)

            if let gRL = geminiRL, gRL.primary != nil {
                popoverNestedBlock(accentColor: Palette.agy) {
                    Text("Gemini")
                        .font(.system(size: 11.5, weight: .semibold))
                    if let pw = gRL.primary {
                        compactWindowRow(window: pw, qe: gemini5hQE, baseColor: Palette.agy)
                    }
                    if let sw = gRL.secondary {
                        compactWindowRow(window: sw, qe: geminiWeekQE, baseColor: Palette.agy)
                    }
                }
            }

            if let pRL = partnerRL, pRL.primary != nil {
                let pPeak = pRL.peakEffectiveUsedPercent()
                popoverNestedBlock(accentColor: Palette.quota(pPeak, base: Palette.partner)) {
                    Text("Claude & GPT")
                        .font(.system(size: 11.5, weight: .semibold))
                    if let pw = pRL.primary {
                        compactWindowRow(window: pw, qe: partner5hQE, baseColor: Palette.partner)
                    }
                    if let sw = pRL.secondary {
                        compactWindowRow(window: sw, qe: partnerWeekQE, baseColor: Palette.partner)
                    }
                }
            }

            if let tip = googleFailoverTip(geminiRL: geminiRL, partnerRL: partnerRL) {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.triangle.branch")
                        .font(.system(size: 10))
                        .foregroundStyle(Palette.agy)
                    Text(tip)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .padding(.top, 2)
            }
        }
    }

    private func googleFailoverTip(geminiRL: RateLimitSnapshot?, partnerRL: RateLimitSnapshot?) -> String? {
        guard let gPeak = geminiRL?.peakEffectiveUsedPercent(),
              let pPeak = partnerRL?.peakEffectiveUsedPercent() else {
            return nil
        }
        if pPeak >= 85 && gPeak <= 55 {
            return "Claude & GPT 接近上限，同账号 Gemini 仅用 \(Int(gPeak.rounded()))% 可无缝承接"
        }
        if gPeak >= 85 && pPeak <= 45 {
            return "Gemini 接近上限，同账号 Claude & GPT 仅用 \(Int(pPeak.rounded()))% 可分流"
        }
        return nil
    }

    private func compactWindowRow(
        window w: RateLimitWindowInfo,
        qe: QuotaTokenEstimate?,
        baseColor: Color
    ) -> some View {
        let pct = w.effectiveUsedPercent()
        let tint = Palette.quota(pct, base: baseColor)
        let isIdle = w.isIdleFull()
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Text(w.limitTitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                if isIdle, let rem = qe?.remainingEstimatedTokens, rem > 0 {
                    let turnHint = qe?.estimatedRemainingTurns.map { " (\($0 >= 1 ? Formatters.turns($0) : ""))" } ?? ""
                    Text("· 满额可用 ≈\(Formatters.tokens(rem))\(turnHint)")
                        .font(.system(size: 10.5))
                        .monospacedDigit()
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                } else {
                    if let qe, qe.localExactTokens > 0 {
                        Text("· 本机 \(Formatters.tokens(qe.localExactTokens))")
                            .font(.system(size: 10.5))
                            .monospacedDigit()
                            .foregroundStyle(.tertiary)
                    }
                    if let pace = w.weeklyPace(), pace.level == .fast || pace.level == .critical {
                        Text("· \(pace.shortBadgeText)")
                            .font(.system(size: 10.5))
                            .monospacedDigit()
                            .foregroundStyle(Palette.pace(pace.level))
                            .lineLimit(1)
                    } else {
                        Text("· \(w.shortCountdownText())")
                            .font(.system(size: 10.5))
                            .monospacedDigit()
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                Text(Formatters.percent(pct, digits: 0))
                    .font(.system(size: 12, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(tint)
            }
            SplitQuotaBar(
                totalPercent: pct,
                localPercent: qe?.localUsedPercent,
                syncedPeersPercent: qe?.syncedPeersUsedPercent ?? 0,
                color: tint,
                height: 5
            )
        }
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
                    return "峰 \(pk.hourLabel) · \(Formatters.tokens(pk.total))"
                }
                return Formatters.tokens(snap.today.totalTokens)
            } else {
                return activeDayPt.map { "\(Formatters.monthDay.string(from: $0.date)) · \(Formatters.tokens($0.bucket.totalTokens))" }
                    ?? Formatters.tokens(snap.last7Days.totalTokens)
            }
        }()

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Picker("", selection: $store.popoverTrendScope) {
                    Text("今日分时").tag(PopoverTrendScope.todayHourly)
                    Text("近7天").tag(PopoverTrendScope.weekDaily)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.mini)
                .frame(width: 112)

                Spacer(minLength: 4)

                if (isHourly && store.popoverPinnedHour != nil) || (!isHourly && store.popoverPinnedDay != nil) {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 8.5))
                        .foregroundStyle(Palette.codex)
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
                Chart {
                    ForEach(snap.todayHourly) { h in
                        let isHighlighted = (activeHrBin?.hour == h.hour) || (store.popoverPinnedHour == h.hour)
                        BarMark(x: .value("时", String(h.hour)), y: .value("Token", Double(h.codexTokens)), width: .ratio(0.70))
                            .foregroundStyle(by: .value("来源", "Codex"))
                            .opacity((store.popoverPinnedHour != nil && !isHighlighted) ? 0.5 : 1.0)
                            .cornerRadius(1.5)
                        BarMark(x: .value("时", String(h.hour)), y: .value("Token", Double(h.agyTokens)), width: .ratio(0.70))
                            .foregroundStyle(by: .value("来源", "Antigravity"))
                            .opacity((store.popoverPinnedHour != nil && !isHighlighted) ? 0.5 : 1.0)
                            .cornerRadius(1.5)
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
                .frame(height: 76)
            } else {
                Chart {
                    ForEach(days) { d in
                        let isSel = (store.popoverPinnedDay.map { Formatters.calendarUTC8.isDate($0, inSameDayAs: d.date) } ?? false)
                            || (activeDayPt.map { Formatters.calendarUTC8.isDate($0.date, inSameDayAs: d.date) } ?? false)
                        BarMark(x: .value("日期", d.date, unit: .day), y: .value("Token", Double(d.codexTokens)), width: .fixed(24))
                            .foregroundStyle(by: .value("来源", "Codex"))
                            .opacity((store.popoverPinnedDay != nil && !isSel) ? 0.5 : 1.0)
                            .cornerRadius(2)
                        BarMark(x: .value("日期", d.date, unit: .day), y: .value("Token", Double(d.agyTokens)), width: .fixed(24))
                            .foregroundStyle(by: .value("来源", "Antigravity"))
                            .opacity((store.popoverPinnedDay != nil && !isSel) ? 0.5 : 1.0)
                            .cornerRadius(2)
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
                .frame(height: 76)
            }
        }
        .onHover { inside in
            if !inside {
                store.clearUnpinnedPopoverHover()
            }
        }
    }

    private var sources: some View {
        let cx = snap.codexBucket.totalTokens, ag = snap.agyBucket.totalTokens
        let total = max(1, cx + ag)
        return VStack(alignment: .leading, spacing: 10) {
            sectionLabel("近 30 天来源")
            GeometryReader { geo in
                HStack(spacing: 2) {
                    Capsule().fill(Palette.codex)
                        .frame(width: max(3, geo.size.width * CGFloat(cx) / CGFloat(total) - 1))
                    Capsule().fill(Palette.agy)
                }
            }
            .frame(height: 6)
            sourceRow("OpenAI · Codex", Palette.codex, cx, Double(cx) / Double(total))
            sourceRow("Google · Antigravity", Palette.agy, ag, Double(ag) / Double(total))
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
            Text(Formatters.percent(share * 100))
                .font(.system(size: 12))
                .monospacedDigit()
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
            HStack {
                sectionLabel(isToday ? "今日活跃项目" : "近 30 天项目")
                Spacer()
                Picker("", selection: $store.popoverProjectScope) {
                    Text("今日").tag(PopoverProjectScope.today)
                    Text("30天").tag(PopoverProjectScope.d30)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.mini)
                .frame(width: 84)
            }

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
                                .frame(width: 50, alignment: .trailing)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Button {
                store.openDashboard()
            } label: {
                Text("打开面板")
            }
            .buttonStyle(.plain)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Palette.codex)

            Spacer()

            Button {
                store.openSettingsFrontmost()
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 12))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("设置 (⌘,)")

            Button("退出") { NSApp.terminate(nil) }
                .buttonStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color.primary.opacity(0.04))
    }

    // MARK: Helpers

    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.system(size: 13, weight: .medium))
                .monospacedDigit()
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
    }

    private func iconButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help(help)
    }
}
