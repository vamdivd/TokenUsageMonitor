import SwiftUI

/// Shared by the menu bar and dashboard. Only present providers with real readings.
struct QuotaBoard: View {
    @ObservedObject var store: UsageStore
    var compact = false

    var inspection: QuotaSlot?
    @ViewState private var hover: QuotaSlot?
    @ViewState private var preview: QuotaSlot?
    @FocusState private var focus: QuotaSlot?

    var body: some View {
        TimelineView(.everyMinute) { _ in
            let now = Date()
            let groups = store.quotaGroups
            let dials = QuotaDial.visible(groups, selecting: store.boardGooglePool, now: now)
            let statuses = QuotaStatus.prioritized(groups: groups, traces: store.quotaTraces, now: now)
            if !dials.isEmpty {
                VStack(spacing: 9) {
                    panels(dials, groups: groups, statuses: statuses, now: now)
                    if store.paceNotificationsEnabled {
                        ForEach(statuses.filter(\.fast)) { status in
                            paceNotice(status)
                        }
                    }
                }
            }
        }
        .onDisappear { hover = nil; preview = nil; focus = nil }
        .task(id: hover) {
            guard let hover else { preview = nil; return }
            if preview == nil {
                do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            }
            guard self.hover == hover, !Task.isCancelled else { return }
            preview = hover
        }
    }

    @ViewBuilder private func panels(_ dials: [QuotaDial], groups: [QuotaGroup],
                                     statuses: [QuotaStatus], now: Date) -> some View {
        let pools = groups.map(\.pool).filter { $0 != .codex }
        let cards = HStack(spacing: 10) {
            ForEach(dials) { dial in
                QuotaDialView(dial: dial, pools: pools, horizontal: compact && dials.count == 1,
                              selected: $store.preferredGooglePool, hover: $hover, focus: $focus) { window in
                    store.showQuota(dial.id, window: window, openWindow: compact)
                }
            }
        }
        let visible = statuses.filter { status in dials.contains { $0.id == status.id.pool } }
        let slot = inspection ?? preview ?? focus
        let panel = QuotaPanel(store: store, compact: compact, dials: dials, statuses: visible,
                               month: QuotaResetMonth(now: now, dials: dials), inspection: slot)
        if compact {
            VStack(spacing: 10) {
                cards.fixedSize(horizontal: false, vertical: true)
                panel
            }
        } else {
            HStack(spacing: 10) {
                cards.frame(minWidth: dials.count > 1 ? 354 : 174, maxWidth: .infinity)
                panel.frame(minWidth: 270, maxWidth: .infinity)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func paceNotice(_ status: QuotaStatus) -> some View {
        let viewing = store.selectedTrend?.period == status.id.period &&
            (status.id.pool == .codex ? store.selectedTrend?.pool == .codex :
                (store.selectedTrend?.pool != .codex && store.boardGooglePool == status.id.pool))
        return Button {
            if viewing { store.selectedTrend = nil }
            else { store.showTrend(status.id) }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "gauge.with.dots.needle.67percent").foregroundStyle(.orange)
                Text(status.id.name + " 消耗偏快").fontWeight(.semibold)
                Spacer(minLength: 1)
                Text(viewing ? (status.reading.paceText ?? status.outcome) : status.outcome).foregroundStyle(.secondary)
                Image(systemName: viewing ? "calendar" : "chart.xyaxis.line").foregroundStyle(.secondary)
            }
            .font(.callout).lineLimit(1).minimumScaleFactor(0.8)
            .padding(.horizontal, 11).padding(.vertical, 8)
            .background(.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(NavigationRowStyle())
        .help(viewing ? "返回重置日历" : (status.reading.paceText ?? "") + "。按近期速度估算，点按查看趋势。")
    }
}

private struct QuotaPanel: View {
    @ObservedObject var store: UsageStore
    let compact: Bool
    let dials: [QuotaDial]
    let statuses: [QuotaStatus]
    let month: QuotaResetMonth
    let inspection: QuotaSlot?

    private var selected: QuotaSlot? {
        guard let slot = store.selectedTrend else { return nil }
        // Follow the active Antigravity group when the user switches it on the dial.
        guard let dial = dials.first(where: { ($0.id == .codex) == (slot.pool == .codex) }) else { return statuses.first?.id }
        return QuotaSlot(pool: dial.id, period: dial.group.weeklyOnly ? .weekly : slot.period)
    }

    var body: some View {
        let slot = selected
        let inspecting = statuses.first(where: { $0.id == inspection })
        VStack(spacing: 9) {
            HStack(spacing: 5) {
                if let slot {
                    selectors(slot)
                } else {
                    Text(month.title).font(.system(size: 15, weight: .bold, design: .rounded))
                    ViewThatFits(in: .horizontal) {
                        Text("周重置").font(.system(size: 11.5, weight: .medium)).foregroundStyle(.secondary).fixedSize()
                        Color.clear.frame(width: 0)
                    }
                }
                Spacer(minLength: 0)
                SlidingPicker(title: "额度视图", selection: Binding(get: { slot != nil }, set: { on in
                    store.selectedTrend = on ? statuses.first?.id : nil
                }), options: [false, true], compact: true) { $0 ? "趋势" : "日历" }
            }
            .lineLimit(1).padding(.horizontal, 5).frame(height: 22)
            ResetCalendar(dials: dials, month: month) { dial in
                if let weekly = dial.weekly {
                    store.showQuota(dial.id, window: weekly.window, openWindow: compact)
                }
            }
            .frame(minHeight: 174)
            .opacity(slot == nil ? 1 : 0)
            .allowsHitTesting(slot == nil)
            .disabled(slot != nil)
            .accessibilityHidden(slot != nil)
            .overlay {
                if let slot {
                    QuotaTrendView(slot: slot, status: statuses.first { $0.id == slot })
                        .id(slot)
                }
            }
            .revealPane(on: slot)
        }
        .opacity(inspecting == nil ? 1 : 0)
        .allowsHitTesting(inspecting == nil)
        .accessibilityHidden(inspecting != nil)
        .overlay {
            if let status = inspecting {
                QuotaInspection(status: status, cycle: QuotaHistory.current(
                    in: store.quotaCycles, pool: status.id.pool, window: status.reading.window))
                    .allowsHitTesting(false)
            }
        }
        .revealPane(on: inspecting?.id)
        .padding(.horizontal, 10).padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .modifier(QuotaGlass(tint: nil))
    }

    @ViewBuilder private func selectors(_ slot: QuotaSlot) -> some View {
        Menu {
            ForEach(dials) { dial in
                Button(dial.id.name) {
                    store.showTrend(QuotaSlot(pool: dial.id, period: dial.group.weeklyOnly ? .weekly : slot.period))
                }
            }
        } label: {
            Text(slot.pool.name).font(.system(size: slot.pool == .partner ? 11.5 : 13, weight: .semibold))
                .foregroundStyle(slot.pool.tint)
        }
        .menuStyle(.borderlessButton).fixedSize().disabled(dials.count < 2)
        .accessibilityLabel("选择额度池，当前为" + slot.pool.name)
        if dials.first(where: { $0.id == slot.pool })?.group.weeklyOnly == true {
            Text("7d").font(.callout.weight(.semibold)).foregroundStyle(.secondary)
        } else {
            SlidingPicker(title: "周期", selection: Binding(get: { slot.period }, set: { period in
                store.showTrend(QuotaSlot(pool: slot.pool, period: period))
            }), options: [.fiveHours, .weekly], compact: true) { $0.tag }
        }
    }
}

private struct ResetCalendar: View {
    let dials: [QuotaDial]
    let month: QuotaResetMonth
    let open: (QuotaDial) -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(["一", "二", "三", "四", "五", "六", "日"], id: \.self) { label in
                    Text(label).font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary).frame(maxWidth: .infinity)
                        .accessibilityLabel("星期" + label)
                }
            }
            .padding(.bottom, 5)
            ForEach(month.weeks.indices, id: \.self) { i in
                HStack(spacing: 0) {
                    ForEach(month.weeks[i]) { day in
                        cell(day).frame(maxWidth: .infinity)
                    }
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) {
                    ForEach(dials) { dial in
                        legend(dial, stacked: false)
                    }
                }
                .fixedSize()
                HStack(spacing: 8) {
                    ForEach(dials) { dial in
                        legend(dial, stacked: true).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 6).padding(.top, 9)
        }
        .frame(maxWidth: .infinity)
    }

    private func caption(_ dial: QuotaDial) -> String {
        guard let date = dial.weekly?.reset else {
            return dial.weekly?.countdown ?? "—"
        }
        return Formatters.monthDayShort.string(from: date) + " " + Formatters.timeOnly.string(from: date)
    }

    private func legend(_ dial: QuotaDial, stacked: Bool) -> some View {
        Button {
            open(dial)
        } label: {
            let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 1))
                                 : AnyLayout(HStackLayout(spacing: 5))
            layout {
                HStack(spacing: 5) {
                    Dot(color: dial.id.tint, size: 7)
                    Text(dial.id.name)
                }
                Text(caption(dial)).monospacedDigit().foregroundStyle(.primary.opacity(0.83))
                    .padding(.leading, stacked ? 12 : 0)
            }
            .font(.system(size: 12, weight: .semibold, design: .rounded))
            .lineLimit(1).minimumScaleFactor(0.74)
            .frame(height: stacked ? 32 : 19)
        }
        .buttonStyle(NavigationRowStyle())
        .disabled(dial.weekly == nil)
        .help(dial.id.name + (dial.weekly == nil ? " 暂无周额度" : " · 查看周额度历史（北京时间）"))
        .accessibilityLabel("\(dial.id.name)，每周重置，\(caption(dial))")
    }

    @ViewBuilder private func cell(_ day: QuotaResetMonth.Day) -> some View {
        let matches = dials.filter { day.pools.contains($0.id) }
        let tint = day.pools.count == 1 ? day.pools[0].tint : Color.primary
        let marked = day.today || !day.pools.isEmpty
        let name = Formatters.monthDay.string(from: day.id) + (day.today ? "，今天" : "")
        let info = matches.map { $0.id.name + " " + caption($0) + " 重置" }.joined(separator: "，")
        let label = Text(verbatim: String(day.number))
            .font(.system(size: 13, weight: marked ? .bold : .semibold, design: .rounded))
            .foregroundStyle(.primary.opacity(day.inMonth || marked ? 1 : 0.31))
        Group {
            if matches.count > 1 {
                Menu {
                    ForEach(matches) { dial in
                        Button(dial.id.name + "  " + caption(dial)) { open(dial) }
                    }
                } label: { label }
                .menuStyle(.borderlessButton).menuIndicator(.hidden)
                .frame(width: 32)
                .help(info).accessibilityLabel("\(name)，\(info)")
            } else if let dial = matches.first {
                Button { open(dial) } label: { label.frame(width: 32, height: 21) }
                    .buttonStyle(NavigationRowStyle()).help(info + "\n查看周额度历史")
                    .accessibilityLabel("\(name)，\(info)")
            } else {
                label.accessibilityLabel(name)
            }
        }
        // A native macOS Menu extracts only the text and icon of its label.
        // Apply the selection and dots to the outside of all three controls.
        .padding(.bottom, marked ? 4 : 0)
        .frame(width: 32, height: 25)
        .background {
            if marked {
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(tint.opacity(0.15))
            }
        }
        .overlay(alignment: .bottom) {
            HStack(spacing: 2.5) {
                if day.today {
                    Dot(color: .primary, size: 4)
                }
                ForEach(day.pools) { pool in
                    Dot(color: pool.tint, size: 4)
                }
            }
            .padding(.bottom, 3).allowsHitTesting(false).accessibilityHidden(true)
        }
        .frame(height: 26)
    }
}
