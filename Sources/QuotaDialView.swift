import SwiftUI

/// Provider identity stays fixed on the calendar, even if a quota turns amber or red.
struct DialPalette {
    let dark: Bool

    func color(_ pool: QuotaPool, _ reading: QuotaDial.Reading?) -> Color {
        guard let reading, reading.age == .fresh else { return .secondary }
        if reading.remaining <= 10 {
            return dark ? Color(red: 1, green: 0.42, blue: 0.41) : Color(red: 0.79, green: 0.14, blue: 0.15)
        }
        if reading.remaining <= 20 {
            return dark ? Color(red: 1, green: 0.75, blue: 0.32) : Color(red: 0.63, green: 0.33, blue: 0)
        }
        return pool.tint
    }
}

struct QuotaGlass: ViewModifier {
    var tint: Color?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var solid

    func body(content: Content) -> some View {
        let dark = scheme == .dark
        let calendar = tint == nil
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        let top = dark ? Color(red: 0.185, green: 0.194, blue: 0.214) : .white
        let bottom = dark ? Color(red: 0.10, green: 0.105, blue: 0.12) : Color(white: 0.984)
        let edge = Color.primary.opacity(contrast == .increased ? 0.48 : (dark ? 0.23 : 0.14))
        content.background {
            shape.fill(LinearGradient(colors: [calendar && dark ? Color(white: 0.116) : top,
                                                bottom], startPoint: .top, endPoint: .bottom))
                .overlay {
                    if !solid {
                        shape.fill(RadialGradient(colors: [(tint ?? .blue).opacity(calendar ? 0.07 : (dark ? 0.155 : 0.11)), .clear],
                            center: UnitPoint(x: 0.5, y: calendar ? 0.08 : 0.20),
                            startRadius: 0, endRadius: calendar ? 168 : 113))
                    }
                }
                .overlay(shape.strokeBorder(LinearGradient(colors: [edge, edge.opacity(0.38)],
                                                            startPoint: .topLeading, endPoint: .bottomTrailing),
                                            lineWidth: contrast == .increased ? 1 : 0.8))
                .shadow(color: .black.opacity(dark ? 0.18 : 0.055), radius: 4, y: 2)
        }
    }
}

// Provider marks drawn at display scale, with no network or image resources.
private struct Knot: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let unit = min(rect.width, rect.height) / 96
        for i in 0..<6 {
            var loop = Path()
            loop.move(to: CGPoint(x: 0, y: 13.856))
            loop.addLine(to: CGPoint(x: -24, y: 0))
            loop.addLine(to: CGPoint(x: -24, y: -21))
            loop.addArc(center: CGPoint(x: 0, y: -21), radius: 24,
                        startAngle: .degrees(180), endAngle: .degrees(326), clockwise: false)
            let transform = CGAffineTransform(translationX: rect.midX, y: rect.midY)
                .scaledBy(x: unit, y: unit).rotated(by: CGFloat(i) * .pi / 3)
            path.addPath(loop, transform: transform)
        }
        return path.strokedPath(.init(lineWidth: unit * 6, lineCap: .round, lineJoin: .round))
    }
}

private struct AntigravityMark: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: 50, y: 6))
        p.addCurve(to: CGPoint(x: 78, y: 51), control1: CGPoint(x: 67, y: 6), control2: CGPoint(x: 72, y: 30))
        p.addQuadCurve(to: CGPoint(x: 97, y: 90), control: CGPoint(x: 85, y: 75))
        p.addQuadCurve(to: CGPoint(x: 92, y: 94), control: CGPoint(x: 100, y: 96))
        p.addCurve(to: CGPoint(x: 50, y: 53), control1: CGPoint(x: 72, y: 89), control2: CGPoint(x: 68, y: 53))
        p.addCurve(to: CGPoint(x: 8, y: 94), control1: CGPoint(x: 32, y: 53), control2: CGPoint(x: 28, y: 89))
        p.addQuadCurve(to: CGPoint(x: 3, y: 90), control: CGPoint(x: 0, y: 96))
        p.addQuadCurve(to: CGPoint(x: 22, y: 51), control: CGPoint(x: 15, y: 75))
        p.addCurve(to: CGPoint(x: 50, y: 6), control1: CGPoint(x: 28, y: 30), control2: CGPoint(x: 33, y: 6))
        p.closeSubpath()
        return p.applying(CGAffineTransform(translationX: rect.minX, y: rect.minY)
            .scaledBy(x: rect.width / 100, y: rect.height / 100))
    }
}

/// The two arcs can travel in opposite directions. Only their length interpolates.
private struct DialArc: Shape {
    let start: Double
    let span: Double
    var fraction: Double
    var radius = 0.45

    var animatableData: Double {
        get { fraction }
        set { fraction = newValue }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard fraction > 0 else { return path }
        path.addArc(center: CGPoint(x: rect.midX, y: rect.midY),
                    radius: min(rect.width, rect.height) * radius,
                    startAngle: .degrees(start), endAngle: .degrees(start + span * min(1, fraction)),
                    clockwise: span < 0)
        return path
    }
}

private struct DialFace: View {
    let dial: QuotaDial
    let colors: DialPalette
    let emphasized: QuotaPeriod?
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduced
    @ViewState private var appeared = false

    var body: some View {
        ZStack {
            ForEach(dial.group.periods) { period in
                arcs(period)
            }
            Group {
                if dial.id == .codex {
                    Knot().fill(.primary)
                } else {
                    AntigravityMark().fill(LinearGradient(stops: [
                        .init(color: .primary.opacity(0.34), location: 0.38),
                        .init(color: .primary, location: 0.40)
                    ], startPoint: .top, endPoint: .bottom))
                }
            }
            .frame(width: 28, height: 28)
        }
        .frame(width: 86, height: 86)
        .onAppear { appeared = true }
        .help(dial.group.weeklyOnly ? "外环表示本周剩余额度，内环表示距周额度重置的剩余时间。" : "上弧为 5 小时，下弧为 7 天。彩色外弧表示剩余额度，内弧表示距重置的剩余时间。")
        .accessibilityHidden(true)
    }
    private func arcs(_ period: QuotaPeriod) -> some View {
        let upper = period == .fiveHours
        let start = dial.group.weeklyOnly ? -90.0 : (upper ? 204.0 : 186.0)
        let span = dial.group.weeklyOnly ? 360.0 : (upper ? 132.0 : -192.0)
        let ink: Color = colors.dark ? .white : .black
        let strong = contrast == .increased
        let focused = emphasized == period
        let stroke = StrokeStyle(lineWidth: focused ? 7.8 : 6.4, lineCap: .round)

        return ZStack {
            DialArc(start: start, span: span, fraction: 1)
                .stroke(ink.opacity(strong ? 0.2 : 0.095), style: stroke)
            if let reading = dial.reading(period), reading.age != .expired {
                let live = reading.age == .fresh && !reduced
                let progress = appeared || !live ? 1.0 : 0.0
                let color = colors.color(dial.id, reading)
                let end = endColor(upper: upper, reading: reading, base: color)
                ZStack {
                    DialArc(start: start, span: span, fraction: progress * reading.remaining / 100)
                        .stroke(LinearGradient(colors: [color, end], startPoint: .leading, endPoint: .trailing),
                                style: stroke)
                        .animation(live ? MonitorMotion.measure : nil, value: reading.remaining)
                    if let time = reading.timeFraction {
                        DialArc(start: start, span: span, fraction: progress * time, radius: 0.333)
                            .stroke(ink.opacity(strong ? 0.65 : (focused ? 0.55 : 0.36)),
                                    style: StrokeStyle(lineWidth: 2.75, lineCap: .round))
                            .animation(live ? MonitorMotion.measure : nil, value: reading.countdown)
                    }
                }
                .animation(live ? MonitorMotion.measure : nil, value: appeared)
                // A different cycle or a stale observation is a new reading, not a refill.
                .id(reading.reset)
                .id(reading.age)
            }
        }
        .animation(reduced ? nil : MonitorMotion.select, value: focused)
    }

    private func endColor(upper: Bool, reading: QuotaDial.Reading, base: Color) -> Color {
        guard colors.dark, reading.remaining > 20, reading.age == .fresh else { return base }
        switch dial.id {
        case .codex: return upper ? .mint : Color(red: 0.46, green: 0.94, blue: 0.37)
        case .gemini: return upper ? Color(red: 0.45, green: 0.58, blue: 1) : .mint
        case .partner: return upper ? .indigo : Color(red: 0.97, green: 0.58, blue: 0.91)
        }
    }
}

struct QuotaDialView: View {
    let dial: QuotaDial
    let pools: [QuotaPool]
    let horizontal: Bool
    @Binding var selected: QuotaPool?
    @Binding var hover: QuotaSlot?
    let focus: FocusState<QuotaSlot?>.Binding
    let open: (RateLimitWindowInfo) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var scheme
    private var colors: DialPalette { DialPalette(dark: scheme == .dark) }

    var body: some View {
        Group {
            if horizontal {
                HStack(spacing: 18) {
                    identity
                    readings.frame(maxWidth: 196)
                }
                .padding(.vertical, 14)
            } else {
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    identity
                    Spacer(minLength: 8)
                    readings
                }
                .padding(.horizontal, 9).padding(.top, 10).padding(.bottom, 9)
            }
        }
        .frame(maxWidth: .infinity)
        .modifier(QuotaGlass(tint: dial.id.tint))
        .accessibilityElement(children: .contain)
    }

    private var identity: some View {
        VStack(spacing: 0) {
            let slot = hover ?? focus.wrappedValue
            DialFace(dial: dial, colors: colors, emphasized: slot?.pool == dial.id ? slot?.period : nil)
            Text(dial.id == .codex ? "Codex" : "Antigravity")
                .font(.system(size: 18, weight: .bold, design: .rounded))
                .padding(.top, 6)
            subtitle
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary).lineLimit(1)
                .frame(height: 19).padding(.top, 1)
        }
    }

    private var readings: some View {
        VStack(spacing: horizontal ? 4 : 0) {
            if !dial.group.weeklyOnly { line(.fiveHours, dial.short) }
            line(.weekly, dial.weekly)
        }
        .padding(.vertical, horizontal ? 9 : 4).padding(.horizontal, 2)
        .background(.primary.opacity(scheme == .dark ? 0.055 : 0.035), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.primary.opacity(0.12), lineWidth: 0.7))
    }

    @ViewBuilder private var subtitle: some View {
        if dial.id == .codex {
            let plan = dial.group.rate.planType
            Text(["", "unknown", "未知"].contains(plan.lowercased()) ? "OpenAI" : plan.capitalized)
        } else if pools.count > 1 {
            Menu {
                Button { selected = nil } label: {
                    if selected == nil { Label("自动关注", systemImage: "checkmark") }
                    else { Text("自动关注") }
                }
                Divider()
                ForEach(pools) { pool in
                    Button { selected = pool } label: {
                        if selected == pool {
                            Label(pool.name, systemImage: "checkmark")
                        } else {
                            Text(pool.name)
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(dial.id.name)
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
                }
                .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("Antigravity 额度池，当前为\(dial.id.name)")
            .help("自动关注剩余最紧张的额度池，或手动选择 Gemini 与 Claude & GPT")
        } else {
            Text(dial.id.name)
        }
    }

    private func line(_ period: QuotaPeriod, _ value: QuotaDial.Reading?) -> some View {
        let slot = QuotaSlot(pool: dial.id, period: period)
        let tint = colors.color(dial.id, value)
        let reset = value?.reset.map { Formatters.dateTimeShort.string(from: $0) }
        let status = reset.map { "重置时间 \($0)" } ?? (value?.countdown == "待用" ? "满额待用" : "重置时间未知")
        let summary = value.map { reading in
            if reading.age == .expired { return "上轮已结束" }
            return (reading.age == .stale ? "上次剩余 " : "剩余 ") + reading.label + "，" + status
        } ?? "暂无额度读数"
        let single = dial.group.weeklyOnly
        return Button {
            if let value { open(value.window) }
        } label: {
            HStack(spacing: 4) {
                Text(period.tag)
                    .font(.system(size: single ? 14 : 13, weight: .semibold, design: .rounded))
                    .frame(width: single ? 32 : 30, height: single ? 21 : 19)
                    .background(.primary.opacity(0.08), in: Capsule())
                    .overlay(Capsule().strokeBorder(.primary.opacity(0.16), lineWidth: 0.65))
                VStack(spacing: 0) {
                    if value?.age == .stale {
                        Text("上次").font(.system(size: 9, weight: .medium)).foregroundStyle(.secondary)
                    }
                    Text(value?.label ?? "—")
                        .font(.system(size: single ? 17 : (value?.age == .stale ? 12 : 15),
                                      weight: .bold, design: .rounded))
                        .foregroundStyle(tint)
                        .rollingNumber(value?.age == .fresh ? value?.remaining : nil)
                        .id(value?.reset)
                        .id(value?.age)
                }
                .frame(width: single ? 48 : 43)
                Rectangle().fill(.primary.opacity(0.13)).frame(width: 1, height: single ? 16 : 13)
                Text(value?.countdown ?? "暂无读数")
                    .font(.system(size: single ? 15 : 14, weight: .semibold, design: .rounded))
                    .foregroundStyle(.primary.opacity(0.8))
                    .contentTransition(.numericText(countsDown: true))
                    .animation(reduced || value?.reset == nil ? nil : MonitorMotion.digits, value: value?.countdown)
                    .id(value?.reset)
                    .frame(width: single ? 60 : 56, alignment: .leading)
                    .padding(.leading, 2)
            }
            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.72)
            .frame(maxWidth: .infinity).frame(height: single ? (horizontal ? 54 : 50) : 25)
            .opacity(value == nil ? 0.54 : 1)
        }
        .buttonStyle(NavigationRowStyle())
        .help(summary)
        .focused(focus, equals: slot)
        .disabled(value == nil)
        .onHover { inside in
            if inside && value != nil { hover = slot }
            else if hover == slot { hover = nil }
        }
        .accessibilityLabel("\(dial.id.name)，\(period.name)，\(summary)")
    }
}
