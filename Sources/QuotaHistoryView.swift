import SwiftUI

struct QuotaHistoryPage: View {
    @ObservedObject var store: UsageStore

    private var accent: Color {
        switch store.historyPool {
        case .codex: return Palette.codex
        case .gemini: return Palette.agy
        case .partner: return Palette.partner
        }
    }

    var body: some View {
        let rows = store.visibleCycles
        let selected = rows.first { $0.id == store.selectedCycleID } ?? rows.first
        ScrollView {
            VStack(alignment: .leading, spacing: 19) {
                HStack(spacing: 16) {
                    Picker("额度池", selection: $store.historyPool) {
                        ForEach(QuotaPool.allCases) { Text($0.name).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 335)
                    Picker("周期", selection: $store.historyPeriod) {
                        ForEach(QuotaPeriod.allCases) { Text($0.name).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 154)
                    Spacer()
                    Button {
                        store.exportQuotaHistory()
                    } label: {
                        Label("导出 JSON", systemImage: "square.and.arrow.up")
                    }
                    .disabled(rows.isEmpty)
                }

                if let selected {
                    detail(selected)
                    history(rows, selected: selected)
                } else {
                    ContentUnavailableView {
                        Label("暂无\(store.historyPool.name)\(store.historyPeriod.name)额度记录",
                              systemImage: "clock.badge.questionmark")
                    } description: {
                        Text("需要含重置时间和使用百分比的记录。仅有 Token 日志时无法确定额度周期。")
                    }
                    .frame(minHeight: 250)
                }

                VStack(alignment: .leading, spacing: 5) {
                    Label("如何看待额度变化", systemImage: "info.circle")
                        .font(.cardTitle)
                    Text("按实际用量比例推算满额 Token，包含缓存读取。模型、缓存命中率和未同步设备都会影响结果，下降不代表官方下调限额。")
                    Text("本机采样只使用相隔不超过 30 分钟的连续记录，跳过其他设备活跃的时段。多机粗估要求在使用量不超过 5% 时已有记录，远端用量按小时归入周期。")
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(24)
        }
    }

    private func detail(_ cycle: QuotaCycle) -> some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(spacing: 8) {
                Dot(color: accent, size: 8)
                Text("\(cycle.pool.name) · \(cycle.period.name)额度")
                    .font(.system(size: 16, weight: .semibold))
                Text(cycle.plan).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text("\(date(cycle.start)) – \(date(cycle.end))")
                Text(cycle.shortStatus).foregroundStyle(accent).fontWeight(.medium)
            }
            .font(.callout)
            Divider()
            HStack(alignment: .top, spacing: 14) {
                metric("已记录 Token", value: recorded(cycle),
                       caption: "本机 \(Formatters.tokens(cycle.localTokens)) · 同步 \(Formatters.tokens(cycle.peerTokens))")
                metric("估算满额 Token", value: cycle.estimatedCapacity.map { "≈" + count($0) } ?? "—",
                       caption: cycle.estimatedCapacity == nil ? "样本不足" : (cycle.hourlyEstimate ? "多机按小时粗估" : "本机连续采样"), tint: accent)
                metric("较上一轮", value: delta(cycle),
                       caption: cycle.changePercent != nil ? "相近用法下的变化" : (cycle.rawChangePercent == nil ? "暂不可比" : "仅数值差 · 不可直接比较"),
                       tint: changeColor(cycle))
            }
            .textSelection(.enabled)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("样本 \(count(cycle.sampleTokens)) Token · 有效跨度 \(Formatters.percent(cycle.samplePoints))")
                    Spacer()
                    if let model = cycle.sampleModel {
                        Text(model)
                        Text("缓存占比 \(Formatters.percent(cycle.cacheShare * 100))")
                    }
                }
                Text(cycle.comparisonNote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.callout)
            .monospacedDigit()
        }
        .card(padding: 18)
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

    private func history(_ rows: [QuotaCycle], selected: QuotaCycle) -> some View {
        let scale = Double(rows.compactMap(\.estimatedCapacity).max() ?? 1)
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("周期明细").font(.headline)
                Text("\(rows.count) 轮").foregroundStyle(.secondary)
                Spacer()
                Text("选择一轮查看样本与比较依据").font(.callout).foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                Text("结束 / 重置时间").frame(width: 132, alignment: .leading)
                Text("末次已用").frame(width: 64, alignment: .trailing)
                Text("已记录 Token").frame(width: 124, alignment: .trailing)
                Text("估算满额 Token").frame(maxWidth: .infinity, alignment: .trailing)
                Text("较上轮").frame(width: 76, alignment: .trailing)
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            Divider()
            LazyVStack(spacing: 3) {
                ForEach(rows) { row in
                    Button {
                        store.selectedCycleID = row.id
                    } label: {
                        cycleRow(row, isSelected: row.id == selected.id, scale: scale)
                    }
                    .buttonStyle(.plain)
                    .help("最后采样 \(date(row.lastObserved)) · 原定重置 \(date(row.reset))\n\(row.comparisonNote)")
                }
            }
        }
    }

    private func cycleRow(_ row: QuotaCycle, isSelected: Bool, scale: Double) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(date(row.end)).fontWeight(.medium)
                Text("\(row.shortStatus) · \(row.plan)").font(.caption).foregroundStyle(.secondary)
            }
            .frame(width: 132, alignment: .leading)
            Text(Formatters.percent(row.lastPercent)).frame(width: 64, alignment: .trailing)
            Text(recorded(row)).frame(width: 124, alignment: .trailing)
            HStack(spacing: 8) {
                if let capacity = row.estimatedCapacity {
                    InlineBar(ratio: Double(capacity) / max(1, scale), color: accent, height: 7)
                    Text("≈" + count(capacity)).frame(width: 126, alignment: .trailing)
                } else {
                    Text("—").foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            VStack(alignment: .trailing, spacing: 1) {
                Text(delta(row)).foregroundStyle(changeColor(row))
                if row.changePercent == nil && row.rawChangePercent != nil {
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
        .background(RoundedRectangle(cornerRadius: 8).fill(isSelected ? accent.opacity(0.12) : Color.clear))
    }

    private func date(_ value: Date) -> String { Formatters.dateTimeShort.string(from: value) }
    private func recorded(_ cycle: QuotaCycle) -> String {
        cycle.recordedTokens == 0 && cycle.lastPercent > 0 ? "未采到" : count(cycle.recordedTokens)
    }
    private func count(_ value: Int64) -> String { value.formatted(.number.locale(Locale(identifier: "zh_CN"))) }
    private func delta(_ cycle: QuotaCycle) -> String {
        guard let change = cycle.rawChangePercent else { return "—" }
        return String(format: "%+.1f%%", change)
    }
    private func changeColor(_ cycle: QuotaCycle) -> Color {
        guard let change = cycle.changePercent else { return .secondary }
        return change < 0 ? .orange : .primary
    }
}
