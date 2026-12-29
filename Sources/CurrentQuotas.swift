import SwiftUI

extension QuotaPool {
    var tint: Color {
        switch self {
        case .codex: return Palette.codex
        case .gemini: return Palette.agy
        case .partner: return Palette.partner
        }
    }
}

struct CurrentQuotas: View {
    @ObservedObject var store: UsageStore
    @ViewState private var expanded: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced

    init(store: UsageStore, expanded: Bool = false) {
        self.store = store
        self._expanded = ViewState(initialValue: expanded)
    }

    var body: some View {
        let groups = store.quotaGroups
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                Text("剩余额度").font(.cardTitle)
                if (store.overview?.devices.count ?? 0) > 1 {
                    Text("所有设备").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if !groups.isEmpty {
                    Button {
                        withAnimation(reduced ? nil : .smooth(duration: 0.29)) { expanded.toggle() }
                    } label: {
                        HStack(spacing: 4) {
                            Text(expanded ? "收起明细" : "用量明细")
                            Image(systemName: "chevron.down")
                                .imageScale(.small)
                                .rotationEffect(.degrees(expanded ? -180 : 0))
                        }
                        .padding(.horizontal, 5).padding(.vertical, 3)
                    }
                    .buttonStyle(NavigationRowStyle(pressedScale: 0.96))
                    .foregroundStyle(.secondary)
                }
                Button {
                    store.page = .quotaHistory
                } label: {
                    HStack(spacing: 3) {
                        Text("额度历史")
                        Image(systemName: "chevron.right").imageScale(.small)
                    }
                }
                .buttonStyle(.link)
            }
            ProgressNotice(store: store)
            if groups.isEmpty {
                Label("暂未收到额度读数。使用 Codex 或启动 Antigravity 后，这里会显示可用窗口。", systemImage: "clock")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                QuotaBoard(store: store)
            }
            if let today = store.todayCodexSpeed {
                HStack(spacing: 12) {
                    Image(systemName: "bolt.fill").foregroundStyle(Palette.codex)
                    Text("今日 · 本机 Codex").fontWeight(.medium)
                    Spacer(minLength: 2)
                    Text("原始 \(Formatters.tokens(today.rawTokens))")
                    Divider().frame(height: 12)
                    Text("快速占比 " + today.fastLabel)
                    Divider().frame(height: 12)
                    Text("折算 " + (today.roundedAmount.map(Formatters.tokens) ?? "—")).foregroundStyle(Palette.codex)
                }
                .font(.callout).monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Palette.codex.opacity(0.07), in: RoundedRectangle(cornerRadius: 9))
                .help("今日 00:00 起 · 快速 \(today.fastCalls) / \(today.calls) 次 · 按原始 Token 计算快速占比。\(today.rule)")
            }
            if expanded && !groups.isEmpty {
                Text("各周期已用额度").font(.headline).padding(.top, 3)
                ForEach(groups) { group in
                    if group.id != groups.first?.id { Divider() }
                    HStack(alignment: .top, spacing: 14) {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 6) {
                                Dot(color: group.pool.tint)
                                Text(group.pool.name).font(.headline)
                            }
                            let plan = group.rate.planType
                            if !plan.isEmpty && plan.lowercased() != "unknown" {
                                Text(plan.uppercased()).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                                    .padding(.leading, 14)
                            }
                        }
                        .padding(.top, 18)
                        .frame(width: 119, alignment: .leading)

                        ForEach(group.windows) { window in
                            if window.id != group.windows.first?.id { Divider().frame(height: 56).padding(.top, 10) }
                            if window.age() == .fresh {
                                windowView(window, pool: group.pool)
                            } else {
                                QuotaWaitingRow(store: store, item: window, pool: group.pool, compact: false)
                            }
                        }
                    }
                }
            }
        }
        .card()
    }

    private func windowView(_ item: QuotaGroup.Window, pool: QuotaPool) -> some View {
        let w = item.value
        let qe = item.estimate
        let cycle = QuotaHistory.current(in: store.quotaCycles, pool: pool, window: w)
        let used = w.effectiveUsedPercent()
        let amount = cycle?.recordedTokens ?? ((qe?.localExactTokens ?? 0) + (qe?.syncedPeersExactTokens ?? 0))
        let recorded = amount > 0 && !w.isIdleFull()
        let reset = w.resetsAt.flatMap { $0 > Date() ? Formatters.dateTimeShort.string(from: $0) : nil }
        let comparison = cycle?.changePercent.map { String(format: "%+.1f%%", $0) }
        let helpLines: [String?] = [
            recorded ? "已记录 \(Formatters.integer(Int(amount))) Token" : nil,
            reset.map { "重置时间 \($0)" },
            cycle?.comparisonNote,
            "查看\(pool.name)额度历史"
        ]
        let labelParts: [String?] = [
            pool.name, w.limitTitle, "已用 \(Formatters.percent(used))",
            recorded ? "已记录 \(amount) Token" : nil,
            w.shortCountdownText(),
            comparison.map { "估算满额较上轮 \($0)" }
        ]
        let helpText = helpLines.compactMap { $0 }.joined(separator: "\n")
        let accessibilityText = labelParts.compactMap { $0 }.joined(separator: "，")
        let summary = VStack(alignment: .leading, spacing: 3) {
            Text(w.limitTitle).font(.callout.weight(.medium)).foregroundStyle(.secondary)
            if recorded {
                Text("\(Formatters.tokens(amount)) Token")
                    .font(.system(size: 17, weight: .semibold, design: .rounded))
                    .rollingNumber(Double(amount))
            } else {
                Text(w.isIdleFull() ? "额度可用" : "未采到用量").font(.headline)
            }
            Text(w.shortCountdownText()).font(.callout).foregroundStyle(.secondary)
        }
        .monospacedDigit()
        .lineLimit(1)
        .minimumScaleFactor(0.82)
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                store.showQuota(pool, window: w)
            } label: {
                HStack(spacing: 15) {
                    QuotaRing(percent: used, localPercent: qe?.tokensPerPercent == nil ? nil : qe?.localUsedPercent,
                              syncedPeersPercent: qe?.syncedPeersUsedPercent ?? 0,
                              baseColor: pool.tint, lineWidth: 6, compact: true)
                        .frame(width: 53, height: 53)
                        .padding(.leading, 3)
                    ViewThatFits(in: .horizontal) {
                        if let comparison {
                            HStack(spacing: 12) {
                                summary.fixedSize()
                                Spacer(minLength: 0)
                                VStack(alignment: .trailing, spacing: 4) {
                                    Text(pool == .codex ? "折算满额较上轮" : "估算满额较上轮").font(.caption).foregroundStyle(.secondary)
                                    Text(comparison)
                                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                                        .monospacedDigit()
                                        .foregroundStyle((cycle?.changePercent ?? 0) < 0 ? Palette.decrease : .primary)
                                }
                                .fixedSize()
                            }
                        }
                        summary.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 9)
                .frame(height: 76)
            }
            .buttonStyle(NavigationRowStyle())
            .help(helpText)
            .accessibilityLabel(accessibilityText)
            if let speed = cycle?.localSpeed {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Image(systemName: "bolt.fill").foregroundStyle(pool.tint)
                        Text("本轮最近 · " + (speed.latestMode?.name ?? "未知"))
                        Spacer(minLength: 2)
                        Text("快速占比 " + speed.fastLabel)
                    }
                    HStack(spacing: 5) {
                        Text("本机原始 " + Formatters.tokens(speed.rawTokens))
                        Spacer(minLength: 2)
                        Text("折算 " + (speed.roundedAmount.map(Formatters.tokens) ?? "—"))
                    }
                    .foregroundStyle(.secondary)
                }
                .monospacedDigit().font(.callout).lineLimit(1).minimumScaleFactor(0.77)
                .padding(.horizontal, 9).help(speed.rule + "。按本轮本机原始 Token 计算快速占比。")
            }
            detail(item, cycle: cycle, reset: reset)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func detail(_ item: QuotaGroup.Window, cycle: QuotaCycle?, reset: String?) -> some View {
        let qe = item.estimate
        let local = cycle?.localTokens ?? qe?.localExactTokens
        let synced = cycle?.peerTokens ?? qe?.syncedPeersExactTokens
        return VStack(alignment: .leading, spacing: 5) {
            if let local {
                metric("本机记录", local, pct: qe?.tokensPerPercent == nil ? nil : qe?.localUsedPercent)
            }
            if let synced, synced > 0 {
                metric("已同步设备", synced, pct: qe?.tokensPerPercent == nil ? nil : qe?.syncedPeersUsedPercent)
            }
            if let other = qe?.otherEstimatedTokens, other > 0 {
                metric("其他用量", other, pct: qe?.otherUsedPercent, approximate: true)
            }
            if let remaining = qe?.remainingEstimatedTokens {
                let turns = qe?.estimatedRemainingTurns.map { " · \(Formatters.turns($0))" } ?? ""
                LabeledContent("剩余估算", value: "≈\(Formatters.tokens(remaining))\(turns)")
            }
            if let capacity = cycle?.comparisonCapacity {
                LabeledContent(cycle?.pool == .codex ? "折算满额估算" : "满额估算", value: "≈\(Formatters.tokens(capacity))")
            }
            if let change = cycle?.changePercent {
                LabeledContent("满额较上轮", value: String(format: "%+.1f%%", change))
            }
            if let reset { LabeledContent("重置时间", value: reset) }
        }
        .font(.callout).monospacedDigit().padding(.horizontal, 10)
    }

    private func metric(_ label: String, _ amount: Int64, pct: Double?, approximate: Bool = false) -> some View {
        let note = pct.map { " · \(Formatters.percent($0))" } ?? ""
        return LabeledContent(label, value: (approximate ? "≈" : "") + Formatters.tokens(amount) + note)
            .help("\(Formatters.integer(Int(amount))) Token")
    }
}

struct QuotaWaitingRow: View {
    @ObservedObject var store: UsageStore
    let item: QuotaGroup.Window
    let pool: QuotaPool
    let compact: Bool

    private var title: String {
        guard let reading = QuotaDial.Reading(window: item.value, pool: pool, now: Date(), observedAt: item.observedAt),
              reading.age != .expired else { return item.value.limitTitle + " · 上轮已结束" }
        let reset = reading.reset == nil ? "" : " · \(reading.countdown) 后重置"
        return "\(item.value.limitTitle) · 上次剩余 \(reading.label)" + reset
    }

    var body: some View {
        Button {
            store.showQuota(pool, window: item.value, openWindow: compact)
        } label: {
            Label(title, systemImage: "clock")
                .font(.callout.weight(.medium))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 6).padding(.vertical, compact ? 3 : 12)
        }
        .buttonStyle(NavigationRowStyle())
        .help("查看\(pool.name)额度历史")
    }
}
