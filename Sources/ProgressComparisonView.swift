import SwiftUI

struct ProgressNotice: View {
    @ObservedObject var store: UsageStore
    var compact = false

    var body: some View {
        ForEach(store.progressSignals) { alert in
            Button {
                let cycle = alert.cycle
                store.openProgress(pool: cycle.pool, period: cycle.period, reset: cycle.reset, openWindow: compact)
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: "chart.line.downtrend.xyaxis").foregroundStyle(Palette.decrease)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(alert.title).font(.callout.weight(.semibold))
                        Text("用到 \(alert.latest.id)% 时，\(alert.metric)少 \(alert.decline)")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    if !compact { Text("查看同进度对比").font(.callout).foregroundStyle(Color.accentColor) }
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12).padding(.vertical, 9)
                .background(Palette.decrease.opacity(0.085), in: RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(NavigationRowStyle())
            .help(alert.message)
        }
    }
}

struct ProgressComparisonCard: View {
    let report: ProgressComparison
    let signal: ProgressSignal?
    let threshold: Int
    @ViewState private var rawChart = false
    @ViewState private var excludeCache = false
    @ViewState private var all = false
    @ViewState private var selected: Int?
    @ViewState private var details = false
    init(report: ProgressComparison, signal: ProgressSignal?, threshold: Int,
         excludeCache: Bool = false, all: Bool = false, details: Bool = false) {
        self.report = report
        self.signal = signal
        self.threshold = threshold
        self._excludeCache = ViewState(initialValue: excludeCache)
        self._all = ViewState(initialValue: all)
        self._details = ViewState(initialValue: details)
    }

    private let previousColor = Color(nsColor: .systemGray)
    private var tint: Color { report.cycle.pool.tint }

    private var codex: Bool { report.cycle.pool == .codex }
    private var normalized: Bool { codex && !rawChart }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let latest = report.latest {
                let sample = report.matches.first { $0.id == selected } ?? latest
                let shown = displayRows(latest)
                let maximum = shown.reduce(1.0) {
                    max($0, amount($1) ?? 0, base($1) ?? 0)
                }
                HStack(spacing: 10) {
                    Text("同进度对比").font(.cardTitle)
                    Text("\(report.cycle.pool.name) · \(report.cycle.period.name) · \(shortDate(report.cycle.start)) 起")
                        .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: 0)
                    Picker("Token 范围", selection: $excludeCache) {
                        Text("含缓存").tag(false)
                        Text("去缓存").tag(true)
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                if codex {
                    speedHeader(sample)
                } else {
                    HStack(spacing: 16) {
                        stat("用到 \(sample.id)% 时 · 本机", value: number(sample.current.tokens(excludeCache: excludeCache)), color: tint)
                        stat(referenceName(sample), value: number(Int64(sample.baseline(excludeCache: excludeCache).rounded())))
                        stat("同进度变化", value: delta(sample), color: differenceColor(sample))
                    }
                    .textSelection(.enabled)
                }
                if let signal {
                    Label("疑似缩水 · 用到 \(signal.earlier.id)% 和 \(signal.latest.id)% 时，\(signal.metric)均少了至少 \(threshold)%。",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.callout.weight(.medium)).foregroundStyle(Palette.decrease)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Divider()
                HStack(spacing: 14) {
                    if codex {
                        Picker("图表用量", selection: $rawChart) {
                            Text("折算用量").tag(false)
                            Text("原始 Token").tag(true)
                        }.pickerStyle(.segmented).labelsHidden().fixedSize().controlSize(.small)
                    } else {
                        Text("额度已用").foregroundStyle(.secondary)
                    }
                    Spacer()
                    key("对照值", previousColor)
                    key("本轮", tint)
                    if report.matches.count > compactRows(latest).count {
                        Button(all ? "收起" : "全部 \(report.matches.count) 个进度点") {
                            all.toggle()
                            if !all { selected = nil }
                        }.buttonStyle(.link)
                    }
                }
                .font(.callout)
                if all && shown.count > 7 {
                    ScrollView { chart(shown, sample: sample, maximum: maximum).padding(.trailing, 10) }
                        .frame(height: 286)
                        .defaultScrollAnchor(.bottom)
                } else {
                    chart(shown, sample: sample, maximum: maximum)
                }
                DisclosureGroup(isExpanded: $details) {
                    breakdown(sample)
                } label: {
                    Text("查看 \(sample.id)% 处的 \(sample.references.count) 轮对照记录与计算方式")
                        .font(.callout)
                }
                Text(codex
                     ? "按本机日志中的模式逐笔折算。缓存、任务构成和其他设备都会影响额度，折算值不代表实际扣费。"
                     : "按本机累计 Token 比较。使用构成和其他设备活动会影响结果，下降不代表官方调整了限额。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                HStack(spacing: 10) {
                    Image(systemName: "chart.bar.xaxis").foregroundStyle(.secondary)
                    Text("同进度对比").font(.headline)
                    Text(report.reason).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .card(padding: 18)
    }

    private func amount(_ row: ProgressMatch) -> Double? {
        normalized ? row.current.equivalent(excludeCache: excludeCache) : Double(row.current.tokens(excludeCache: excludeCache))
    }

    private func base(_ row: ProgressMatch) -> Double? {
        normalized ? row.adjustedBaseline(excludeCache: excludeCache) : row.baseline(excludeCache: excludeCache)
    }

    private func speedHeader(_ row: ProgressMatch) -> some View {
        let point = row.current
        let change = row.adjustedChange(excludeCache: excludeCache)
        let rawChange = row.change(excludeCache: excludeCache)
        let reference = row.references.count == 1 ? "对照" : "中位数"
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 14) {
                speedStat("已用 \(row.id)% · " + (excludeCache ? "去缓存" : "原始 Token"), number(point.tokens(excludeCache: excludeCache)),
                          reference + " " + rounded(row.baseline(excludeCache: excludeCache)))
                speedStat("快速模式占比", percent(point.fastShare(excludeCache: excludeCache)),
                          reference + " " + percent(row.referenceFastShare(excludeCache: excludeCache)))
                speedStat("折算用量", rounded(point.equivalent(excludeCache: excludeCache)),
                          reference + " " + rounded(row.adjustedBaseline(excludeCache: excludeCache)), color: tint)
                speedStat("折算后变化", change.map(format) ?? "—", "原始 " + (rawChange.map(format) ?? "—"),
                          color: (change ?? 0) <= -Double(threshold) ? Palette.decrease : .primary)
            }
            .textSelection(.enabled)
            HStack(spacing: 6) {
                Image(systemName: "bolt.fill").foregroundStyle(tint)
                Text(point.speed?.rule ?? "缺少模式记录")
                Text("·")
                Text(referenceName(row))
                Spacer(minLength: 0)
                if row.adjustedChange() == nil {
                    Text("模式或倍率不完整，暂停提醒")
                } else if !row.hasSharedCoverage {
                    Text("同步设备缺少模式记录，暂停缩水提醒")
                } else if let change = row.adjustedChange(), change > -Double(threshold) {
                    Text("折算变化未触发下降提醒 · 阈值  \(threshold)%")
                }
            }
            .font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func speedStat(_ title: String, _ value: String, _ foot: String, color: Color = .primary) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            stat(title, value: value, color: color)
            Text(foot).font(.callout).monospacedDigit().foregroundStyle(.secondary)
        }.lineLimit(1).minimumScaleFactor(0.72).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func compactRows(_ latest: ProgressMatch) -> [ProgressMatch] {
        let matches = report.matches
        guard matches.count > 7 else { return matches }
        let desired = latest.id <= 20 ? [3, 5, 8, 10, 14] : [5, 10, 20, 35, 50, 75, 90]
        var picks: Set<Int> = [latest.id]
        if let signal { picks.insert(signal.earlier.id) }
        if let selected { picks.insert(selected) }
        for n in desired.reversed() where n < latest.id && picks.count < 7 {
            if matches.contains(where: { $0.id == n }) { picks.insert(n) }
        }
        for row in matches.reversed() where row.id < latest.id && picks.count < 7 {
            picks.insert(row.id)
        }
        return matches.filter { picks.contains($0.id) }
    }

    private func displayRows(_ latest: ProgressMatch) -> [ProgressMatch] {
        all ? report.matches : compactRows(latest)
    }

    private func chart(_ rows: [ProgressMatch], sample: ProgressMatch, maximum: Double) -> some View {
        VStack(spacing: 1) {
            ForEach(rows) { row in
                let previous = base(row)
                let amount = amount(row)
                Button {
                    selected = row.id
                } label: {
                    HStack(spacing: 14) {
                        Text("\(row.id)%").fontWeight(.medium).frame(width: 50, alignment: .leading)
                        VStack(spacing: 5) {
                            InlineBar(ratio: (previous ?? 0) / maximum, color: previousColor, height: 7)
                            InlineBar(ratio: (amount ?? 0) / maximum, color: tint, height: 7)
                        }
                        VStack(alignment: .trailing, spacing: 1) {
                            Text(rounded(previous)).foregroundStyle(.secondary)
                            Text(rounded(amount)).fontWeight(.semibold)
                        }
                        .frame(width: 125, alignment: .trailing)
                        Text(delta(row)).foregroundStyle(differenceColor(row))
                            .fontWeight(.semibold).frame(width: 78, alignment: .trailing)
                    }
                    .monospacedDigit().font(.callout)
                    .frame(height: 40).padding(.horizontal, 10)
                }
                .buttonStyle(NavigationRowStyle(selected: row.id == sample.id))
                .accessibilityLabel("已用 \(row.id)%，本机\(normalized ? "折算" : "原始") \(rounded(amount))，\(referenceName(row)) \(rounded(previous)) Token，变化 \(delta(row))")
                .help("采样 \(shortDate(row.current.time)) · \(row.current.calls) 次调用 · \(row.references.count) 轮对照")
            }
        }
    }

    private func breakdown(_ sample: ProgressMatch) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            periodRow("本轮", start: report.cycle.start, point: sample.current)
            ForEach(sample.references, id: \.start) { reference in
                periodRow("对照", start: reference.start, point: reference.point)
            }
            if report.cycle.progress?.overlapsCopy == false && !sample.references.contains(where: { $0.overlapsCopy }),
               sample.current.peerCeiling > 0 || sample.references.contains(where: { $0.point.peerCeiling > 0 }) {
                if let upper = sample.adjustedSharedChangeUpper {
                    Text("多机复核 · 本轮计入边界小时的全部用量，对照轮不计边界小时。按此计算，已知设备合计变化为 " + format(upper) + "。")
                } else if !sample.hasSharedCoverage {
                    Text("旧设备的小时汇总缺少速度，不能验证多机折算用量。请在相关设备升级并重新同步。")
                }
            }
            if codex {
                Text("快速占比按 Token 数计算。每笔调用按当时模式和对应模型倍率换算，先分别累计每轮的折算用量，再取中位数。去缓存时先扣除对应调用的缓存读取。")
                Text("图表可切换口径。提醒始终使用含缓存折算量，并复核去缓存折算量。缺少模式或倍率时不推断为标准模式。")
            }
            if codex, let value = sample.current.equivalent(excludeCache: true),
               let freshChange = sample.adjustedChange(excludeCache: true) {
                Text("去缓存后，本机折算用量 \(rounded(value))，较对照值 \(format(freshChange))。")
            } else if !codex, let freshChange = sample.change(excludeCache: true) {
                Text("剔除缓存读取后，本机 \(number(sample.current.fresh)) Token，较对照值 \(format(freshChange))。")
            }
            Text("前 3 轮中，只选同套餐、同主要模型、用量构成相近且首读不超过 1% 的记录。每个进度点分别取可比轮次的中位数。选中任一行可以核对记录。")
            Text("只计到首次稳定达到该进度的本机读数，允许小数超出最多 0.5 个百分点。跳过缺失进度，回跳后重新确认。")
            Text("提醒要求最新可比进度至少 10%，两点相隔至少 5 个百分点。本机总量及计入同步设备后的保守降幅均需达到 \(threshold)%，去缓存后至少下降 10%。每轮最多通知一次。")
        }
        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        .padding(.top, 8)
    }

    private func periodRow(_ label: String, start: Date, point: ProgressPoint) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("\(label) · \(shortDate(start)) 起").foregroundStyle(.primary)
                Spacer()
                Text("\(shortDate(point.time)) · \(String(format: "%.1f%%", point.percent))")
                Spacer()
                Text("\(point.calls) 次调用")
                if !codex { Text(number(point.tokens(excludeCache: excludeCache))).foregroundStyle(.primary) }
            }
            if let speed = point.speed {
                HStack {
                    Text("原始 \(number(point.tokens(excludeCache: excludeCache)))")
                    Spacer()
                    Text("快速 \(percent(point.fastShare(excludeCache: excludeCache))) · \(speed.fastCalls) 次")
                    Spacer()
                    Text("折算 \(rounded(point.equivalent(excludeCache: excludeCache)))").foregroundStyle(.primary)
                }
                .help(speed.rule)
            }
        }
        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.72)
    }

    private func stat(_ title: String, value: String, color: Color = .primary) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.callout).foregroundStyle(.secondary)
            Text(value).font(.system(size: 24, weight: .semibold, design: .rounded))
                .foregroundStyle(color).monospacedDigit().lineLimit(1).minimumScaleFactor(0.65)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func key(_ title: String, _ color: Color) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 10, height: 7)
            Text(title).foregroundStyle(.secondary)
        }
    }
    private func referenceName(_ row: ProgressMatch) -> String {
        row.references.count == 1 ? "对照 · \(shortDate(row.references[0].start)) 起" : "\(row.references.count) 轮中位数"
    }
    private func shortDate(_ date: Date) -> String {
        "\(Formatters.monthDayShort.string(from: date)) \(Formatters.timeOnly.string(from: date))"
    }
    private func number(_ n: Int64) -> String { n.formatted(.number.locale(Locale(identifier: "zh_CN"))) }
    private func format(_ value: Double) -> String { String(format: "%+.1f%%", value) }
    private func rounded(_ n: Double?) -> String {
        n.flatMap { Int64(exactly: $0.rounded()) }.map(number) ?? "—"
    }
    private func percent(_ p: Double?) -> String { p.map { String(format: "%.1f%%", $0) } ?? "—" }
    private func change(_ row: ProgressMatch) -> Double? {
        normalized ? row.adjustedChange(excludeCache: excludeCache) : row.change(excludeCache: excludeCache)
    }
    private func delta(_ row: ProgressMatch) -> String { change(row).map(format) ?? "—" }
    private func differenceColor(_ row: ProgressMatch) -> Color {
        guard let value = change(row) else { return .secondary }
        if codex { return normalized && value <= -Double(threshold) ? Palette.decrease : .primary }
        return value < 0 ? Palette.decrease : .primary
    }
}
