import SwiftUI

struct QuotaHistoryPage: View {
    @ObservedObject var store: UsageStore

    @ViewState private var recordedMode = false
    @ViewState private var showRaw = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var codex: Bool { store.historyPool == .codex }
    private var accent: Color { store.historyPool.tint }

    var body: some View {
        let rows = store.visibleCycles
        let index = rows.firstIndex { $0.id == store.selectedCycleID } ?? 0
        ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    filters
                        .id("history-top")
                    if !rows.isEmpty {
                        let cycle = rows[index]
                        ProgressComparisonCard(report: ProgressComparison(cycle: cycle, history: rows),
                                               signal: store.progressSignals.first { $0.cycle.id == cycle.id },
                                               threshold: store.progressThreshold)
                            .id(cycle.id)
                        detail(rows, index: index)
                        history(rows, selected: rows[index]) {
                            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                                reader.scrollTo("history-top", anchor: .top)
                            }
                        }
                    } else {
                        ContentUnavailableView {
                            Label("暂无\(store.historyPool.name)\(store.historyPeriod.name)额度记录",
                                  systemImage: "clock.badge.questionmark")
                        } description: {
                            Text("需要重置时间和使用比例来确定周期。仅有 Token 记录时，仍可在概览查看用量。")
                        }
                        .frame(minHeight: 230)
                        .card()
                    }
                    DisclosureGroup {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("满额按已记录用量和额度使用比例推算，含缓存读取。使用模型、缓存占比和其他设备的活动都会影响估算。单轮下降无法证明官方调整了限额。")
                            Text("本机采样要求相邻记录相隔不超过 30 分钟，跳过其他设备活跃的时段。多机粗估要求初次使用比例不超过 5%，远端用量按小时归入周期。")
                        }
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 6)
                    } label: {
                        Label("如何判断额度变化", systemImage: "info.circle").font(.callout)
                    }
                    .padding(.horizontal, 6)
                }
                .padding(22)
            }
            .background(Palette.canvas)
            .onChange(of: store.progressJump) { _, _ in
                reader.scrollTo("history-top", anchor: .top)
            }
        }
    }

    private var filters: some View {
        HStack(spacing: 14) {
            Picker("额度池", selection: $store.historyPool) {
                ForEach(store.monitoredPools) { Text($0.name).tag($0) }
            }
            if store.historyPeriods.count == 1 {
                Text("每周").foregroundStyle(.secondary)
            } else {
                Picker("周期", selection: $store.historyPeriod) {
                    ForEach(store.historyPeriods) { period in
                        Text(store.proHistory && period == .fiveHours ? "5 小时（历史）" : period.name).tag(period)
                    }
                }
            }
            Spacer(minLength: 4)
            Button {
                store.exportQuotaHistory()
            } label: {
                Label("导出 JSON", systemImage: "square.and.arrow.up")
            }
            .disabled(store.visibleCycles.isEmpty)
            .help("导出额度历史，不包含会话标题和项目路径")
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    private func detail(_ rows: [QuotaCycle], index: Int) -> some View {
        let cycle = rows[index]
        let comparable = cycle.changePercent != nil
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Dot(color: accent)
                Text("\(cycle.pool.name) · \(cycle.period.name)额度").font(.cardTitle)
                Text(cycle.plan).font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Text("\(date(cycle.start)) – \(date(cycle.end))")
                    .font(.callout).monospacedDigit().foregroundStyle(.secondary)
                Text(cycle.shortStatus).font(.callout.weight(.medium)).foregroundStyle(accent)
                ControlGroup {
                    Button {
                        if rows.indices.contains(index + 1) { store.selectedCycleID = rows[index + 1].id }
                    } label: { Label("上一轮", systemImage: "chevron.left") }
                    .disabled(index + 1 >= rows.count)
                    .help("上一轮")
                    Button {
                        if rows.indices.contains(index - 1) { store.selectedCycleID = rows[index - 1].id }
                    } label: { Label("下一轮", systemImage: "chevron.right") }
                    .disabled(index == 0)
                    .help("下一轮")
                }
                .labelStyle(.iconOnly)
                .controlSize(.small)
                .fixedSize()
            }
            .lineLimit(1)
            if codex {
                if let speed = cycle.localSpeed {
                    HStack(alignment: .top, spacing: 18) {
                        metric("本机原始 Token", value: count(speed.rawTokens),
                               caption: "\(Formatters.integer(speed.calls)) 次调用")
                        metric("快速模式占比", value: speed.fastLabel,
                               caption: "快速 \(Formatters.tokens(speed.fastTokens)) · 标准 \(Formatters.tokens(speed.standardTokens))")
                        metric("本机折算用量", value: speed.roundedAmount.map(count) ?? "—",
                               caption: speed.rule, tint: accent)
                    }.textSelection(.enabled)
                    if speed.unknownTokens > 0 || speed.ultrafastTokens > 0 {
                        Text("未知模式 \(count(speed.unknownTokens)) Token · 极速模式 \(count(speed.ultrafastTokens)) Token")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                } else {
                    Text("本轮没有本机调用，无法计算本机快速占比。").foregroundStyle(.secondary)
                }
                HStack(spacing: 12) {
                    Text("已记录 \(Formatters.tokens(cycle.recordedTokens)) Token（含同步）")
                    Spacer()
                    if let full = cycle.adjustedCapacity {
                        Text("折算满额 ≈" + count(full))
                    } else if let full = cycle.estimatedCapacity {
                        Text("原始满额 ≈" + count(full))
                    }
                    Text("较上轮 " + (comparable ? delta(cycle) : "—")).foregroundStyle(changeColor(cycle))
                }
                .font(.callout).foregroundStyle(.secondary).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            } else {
                HStack(alignment: .top, spacing: 18) {
                    metric("已记录 Token", value: recorded(cycle),
                           caption: "本机 \(Formatters.tokens(cycle.localTokens)) · 同步 \(Formatters.tokens(cycle.peerTokens))")
                    metric("估算满额 Token", value: cycle.estimatedCapacity.map { "≈" + count($0) } ?? "—",
                           caption: cycle.estimatedCapacity == nil ? "样本不足" : (cycle.hourlyEstimate ? "多机按小时粗估" : "本机连续采样"), tint: accent)
                    metric("较上一轮", value: comparable ? delta(cycle) : "—",
                           caption: comparable ? "相近用法下的变化" :
                            (cycle.rawChangePercent == nil ? "暂不可比" : "仅数值差 \(delta(cycle))"),
                           tint: changeColor(cycle))
                }
                .textSelection(.enabled)
            }
            if rows.count >= 3 { timeline(rows, selectedIndex: index) }
            Divider()
            VStack(alignment: .leading, spacing: 5) {
                Label(cycle.comparisonNote, systemImage: comparable ? "checkmark.circle" : "info.circle")
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 7) {
                    Text("样本 \(count(cycle.sampleTokens)) Token · 跨度 \(String(format: "%.1f", cycle.samplePoints)) 个百分点")
                    Spacer(minLength: 4)
                    if let model = cycle.sampleModel {
                        Text(model).lineLimit(1).truncationMode(.middle)
                        Text("缓存 \(Formatters.percent(cycle.cacheShare * 100))")
                    }
                }
                .foregroundStyle(.secondary).monospacedDigit()
                .help("最后采样 \(date(cycle.lastObserved)) · 输出占比 \(Formatters.percent(cycle.outputShare * 100))")
            }
            .font(.callout)
        }
        .card(padding: 20)
    }

    private func timeline(_ rows: [QuotaCycle], selectedIndex: Int) -> some View {
        let countShown = min(12, rows.count)
        let first = min(max(0, selectedIndex - countShown / 2), rows.count - countShown)
        let visible = Array(rows[first..<(first + countShown)].reversed())
        let canChoose = codex || visible.contains { $0.estimatedCapacity != nil }
        let showRecorded = codex ? showRaw : recordedMode || !canChoose
        func amount(_ cycle: QuotaCycle) -> Int64? {
            guard codex else { return showRecorded ? cycle.recordedTokens : cycle.estimatedCapacity }
            return showRecorded ? cycle.localSpeed?.rawTokens : cycle.localSpeed?.roundedAmount
        }
        let peak = max(1, visible.compactMap(amount).max() ?? 0)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(codex ? "本机周期用量" : "周期趋势").font(.headline)
                Text("按重置时间排列").font(.caption).foregroundStyle(.secondary)
                Spacer()
                if canChoose {
                    Picker("趋势指标", selection: codex ? $showRaw : $recordedMode) {
                        Text(codex ? "折算用量" : "估算满额").tag(false)
                        Text(codex ? "原始 Token" : "已记录").tag(true)
                    }
                    .pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
                } else {
                    Text("已记录 Token").font(.callout).foregroundStyle(.secondary)
                }
            }
            HStack(alignment: .bottom, spacing: 4) {
                ForEach(visible) { item in
                    column(item, value: amount(item), peak: peak,
                           selected: item.id == rows[selectedIndex].id, recorded: showRecorded)
                }
            }
        }
    }

    private func column(_ row: QuotaCycle, value: Int64?, peak: Int64, selected: Bool, recorded: Bool) -> some View {
        let missing = value == nil || (recorded && value == 0 && row.lastPercent > 0)
        let label = missing ? "—" : Formatters.compactTokens(value ?? 0)
        let full = missing ? "未采到" : count(value ?? 0) + " Token"
        let kind = codex ? (recorded ? "本机原始" : "本机折算") : (recorded ? "已记录" : "估算满额")
        let dateLabel = Formatters.monthDayShort.string(from: row.end)
        let height = 61 * CGFloat(value ?? 0) / CGFloat(peak)
        return Button {
            store.selectedCycleID = row.id
        } label: {
            VStack(spacing: 3) {
                Text(label)
                    .font(.system(size: 10.5, weight: selected ? .semibold : .regular))
                    .lineLimit(1).minimumScaleFactor(0.78)
                ZStack(alignment: .bottom) {
                    if missing {
                        Image(systemName: "minus").font(.caption).foregroundStyle(.secondary)
                    } else if height > 0 {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(accent.opacity(selected ? 1 : 0.36))
                            .frame(maxWidth: 34)
                            .frame(height: max(1, height))
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 61, maxHeight: 61, alignment: .bottom)
                Text(dateLabel).font(.caption.weight(selected ? .bold : .regular))
                if row.period == .fiveHours {
                    Text(Formatters.timeOnly.string(from: row.end)).font(.caption2)
                }
            }
            .monospacedDigit()
            .foregroundStyle(selected ? Color.primary : Color.secondary)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(NavigationRowStyle(selected: selected))
        .help("\(date(row.end)) · \(kind) \(full)")
        .accessibilityLabel("\(date(row.end))，\(kind) \(full)")
    }

    private func metric(_ title: String, value: String, caption: String, tint: Color = .primary) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.callout).foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 25, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(tint)
                .minimumScaleFactor(0.65)
                .lineLimit(1)
            Text(caption).font(.callout).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func history(_ rows: [QuotaCycle], selected: QuotaCycle, showDetail: @escaping () -> Void) -> some View {
        let scale = rows.compactMap { codex ? $0.localSpeed?.adjustedTokens : $0.estimatedCapacity.map(Double.init) }.max() ?? 1
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("周期明细").font(.cardTitle)
                Text("\(rows.count) 轮").foregroundStyle(.secondary)
                Spacer()
                Text("使用比例取自各轮最后一次采样").font(.callout).foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                Text("结束 / 重置时间").frame(width: 132, alignment: .leading)
                Text("末次已用").frame(width: 64, alignment: .trailing)
                Text(codex ? "本机原始 Token" : "已记录 Token").frame(width: 124, alignment: .trailing)
                Text(codex ? "本机折算用量" : "估算满额 Token").frame(maxWidth: .infinity, alignment: .trailing)
                Text(codex ? "快速占比" : "较上轮").frame(width: 76, alignment: .trailing)
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            Divider()
            LazyVStack(spacing: 3) {
                ForEach(rows) { row in
                    Button {
                        store.selectedCycleID = row.id
                        showDetail()
                    } label: {
                        cycleRow(row, isSelected: row.id == selected.id, scale: scale)
                    }
                    .buttonStyle(NavigationRowStyle(selected: selected.id == row.id))
                    .help("最后采样 \(date(row.lastObserved)) · 原定重置 \(date(row.reset))\n\(row.comparisonNote)")
                }
            }
        }
        .card()
    }

    private func cycleRow(_ row: QuotaCycle, isSelected: Bool, scale: Double) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(date(row.end)).fontWeight(.medium)
                Text("\(row.shortStatus) · \(row.plan)").font(.caption).foregroundStyle(.secondary)
            }
            .frame(width: 132, alignment: .leading)
            Text(Formatters.percent(row.lastPercent)).frame(width: 64, alignment: .trailing)
            Text(codex ? (row.localSpeed.map { count($0.rawTokens) } ?? "—") : recorded(row))
                .frame(width: 124, alignment: .trailing)
            HStack(spacing: 8) {
                let amount = codex ? row.localSpeed?.roundedAmount : row.estimatedCapacity
                if let capacity = amount {
                    InlineBar(ratio: Double(capacity) / max(1, scale), color: accent, height: 7)
                    Text((codex ? "" : "≈") + count(capacity)).frame(width: 126, alignment: .trailing)
                } else {
                    Text("—").foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            VStack(alignment: .trailing, spacing: 1) {
                if codex {
                    Text(row.localSpeed?.fastLabel ?? "—").minimumScaleFactor(0.72)
                } else {
                    Text(delta(row)).foregroundStyle(changeColor(row))
                }
                if !codex && row.changePercent == nil && row.rawChangePercent != nil {
                    Text("仅数值差").font(.caption2).foregroundStyle(.secondary)
                }
            }
            .frame(width: 76, alignment: .trailing)
        }
        .font(.body)
        .monospacedDigit()
        .lineLimit(1)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .contentShape(Rectangle())
        .fontWeight(isSelected ? .medium : .regular)
    }

    private func date(_ value: Date) -> String { Formatters.dateTimeShort.string(from: value) }
    private func recorded(_ cycle: QuotaCycle) -> String {
        cycle.recordedTokens == 0 && cycle.lastPercent > 0 ? "未采到" : count(cycle.recordedTokens)
    }
    private func count(_ value: Int64) -> String { value.formatted(.number.locale(Locale(identifier: "zh_CN"))) }
    private func delta(_ cycle: QuotaCycle) -> String {
        guard let change = codex ? cycle.changePercent : cycle.rawChangePercent else { return "—" }
        return String(format: "%+.1f%%", change)
    }
    private func changeColor(_ cycle: QuotaCycle) -> Color {
        guard let change = cycle.changePercent else { return .secondary }
        return change < 0 ? Palette.decrease : .primary
    }
}
