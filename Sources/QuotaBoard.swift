import SwiftUI

/// Shared by the menu bar and dashboard. Only present providers with real readings.
struct QuotaBoard: View {
    @ObservedObject var store: UsageStore
    var compact = false

    var body: some View {
        TimelineView(.everyMinute) { _ in
            let now = Date()
            let groups = store.quotaGroups
            let dials = QuotaDial.visible(groups, selecting: store.boardGooglePool, now: now)
            let pools = groups.map(\.pool).filter { $0 != .codex }
            let cards = HStack(spacing: 10) {
                ForEach(dials) { dial in
                    QuotaDialView(dial: dial, pools: pools, horizontal: compact && dials.count == 1,
                                  selected: $store.boardGooglePool) { window in
                        store.showQuota(dial.id, window: window, openWindow: compact)
                    }
                }
            }
            let calendar = ResetCalendar(dials: dials, month: QuotaResetMonth(now: now, dials: dials)) { dial in
                if let weekly = dial.weekly {
                    store.showQuota(dial.id, window: weekly.window, openWindow: compact)
                }
            }
            if !dials.isEmpty {
                if compact {
                    VStack(spacing: 10) {
                        cards.fixedSize(horizontal: false, vertical: true)
                        calendar
                    }
                } else {
                    HStack(spacing: 10) {
                        cards.frame(minWidth: dials.count > 1 ? 354 : 174, maxWidth: .infinity)
                        calendar.frame(minWidth: 270, maxWidth: .infinity)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

private struct ResetCalendar: View {
    let dials: [QuotaDial]
    let month: QuotaResetMonth
    let open: (QuotaDial) -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(month.title).font(.system(size: 15, weight: .bold, design: .rounded))
                Spacer()
                Text("每周重置").font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 6).padding(.bottom, 9)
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
        .padding(.horizontal, 10).padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .modifier(QuotaGlass(tint: nil))
    }

    private func caption(_ dial: QuotaDial) -> String {
        guard let date = dial.weekly?.reset else {
            return dial.weekly?.countdown == "待用" ? "待用" : "—"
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
