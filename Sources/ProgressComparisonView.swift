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
                        Text("用到 \(alert.latest.id)% 时，本机 Token 少 \(alert.decline)")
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

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            if let latest = report.latest {
                let sample = report.matches.first { $0.id == selected } ?? latest
                let shown = displayRows(latest)
                let maximum = shown.reduce(1.0) {
                    max($0, Double($1.current.tokens(excludeCache: excludeCache)), $1.baseline(excludeCache: excludeCache))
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
                HStack(spacing: 16) {
                    stat("用到 \(sample.id)% 时 · 本机", value: number(sample.current.tokens(excludeCache: excludeCache)), color: tint)
                    stat(referenceName(sample), value: number(Int64(sample.baseline(excludeCache: excludeCache).rounded())))
                    stat("同进度变化", value: delta(sample), color: differenceColor(sample))
                }
                .textSelection(.enabled)
                if let signal {
                    Label("疑似缩水 · 用到 \(signal.earlier.id)% 和 \(signal.latest.id)% 时，本机总量均少了至少 \(threshold)%。",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.callout.weight(.medium)).foregroundStyle(Palette.decrease)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Divider()
                HStack(spacing: 14) {
                    Text("额度已用").foregroundStyle(.secondary)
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
                Text("按本机累计 Token 比较。使用构成和其他设备活动会影响结果，下降不代表官方调整了限额。")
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
                let previous = row.baseline(excludeCache: excludeCache)
                let amount = row.current.tokens(excludeCache: excludeCache)
                Button {
                    selected = row.id
                } label: {
                    HStack(spacing: 14) {
                        Text("\(row.id)%").fontWeight(.medium).frame(width: 50, alignment: .leading)
                        VStack(spacing: 5) {
                            InlineBar(ratio: previous / maximum, color: previousColor, height: 7)
                            InlineBar(ratio: Double(amount) / maximum, color: tint, height: 7)
                        }
                        VStack(alignment: .trailing, spacing: 1) {
                            Text(number(Int64(previous.rounded()))).foregroundStyle(.secondary)
                            Text(number(amount)).fontWeight(.semibold)
                        }
                        .frame(width: 125, alignment: .trailing)
                        Text(delta(row)).foregroundStyle(differenceColor(row))
                            .fontWeight(.semibold).frame(width: 78, alignment: .trailing)
                    }
                    .monospacedDigit().font(.callout)
                    .frame(height: 40).padding(.horizontal, 10)
                }
                .buttonStyle(NavigationRowStyle(selected: row.id == sample.id))
                .accessibilityLabel("已用 \(row.id)%，本机 \(amount) Token，\(referenceName(row)) \(Int64(previous.rounded())) Token，变化 \(delta(row))")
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
                let bound = format(sample.sharedChangeUpper)
                Text("多机复核 · 本轮计入边界小时的全部用量，对照轮不计边界小时。按此计算，已知设备合计变化为 " + bound + "。")
            }
            if let freshChange = sample.change(excludeCache: true) {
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
        HStack {
            Text("\(label) · \(shortDate(start)) 起").foregroundStyle(.primary)
            Spacer()
            Text("\(shortDate(point.time)) · \(String(format: "%.1f%%", point.percent))")
            Spacer()
            Text("\(point.calls) 次调用")
            Text(number(point.tokens(excludeCache: excludeCache))).foregroundStyle(.primary)
                .frame(width: 125, alignment: .trailing)
        }
        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.78)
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
    private func delta(_ row: ProgressMatch) -> String { row.change(excludeCache: excludeCache).map(format) ?? "—" }
    private func differenceColor(_ row: ProgressMatch) -> Color {
        (row.change(excludeCache: excludeCache) ?? 0) < 0 ? Palette.decrease : .primary
    }
}
