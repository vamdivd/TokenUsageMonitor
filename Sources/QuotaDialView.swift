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

private struct DialFace: View {
    let dial: QuotaDial
    let colors: DialPalette
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        ZStack {
            Canvas { context, size in
                let diameter = min(size.width, size.height)
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                func arc(_ start: Double, _ span: Double, _ fraction: Double, _ radius: CGFloat,
                         _ weight: CGFloat, _ shading: GraphicsContext.Shading) {
                    guard fraction > 0 else { return }
                    var p = Path()
                    p.addArc(center: center, radius: diameter * radius, startAngle: .degrees(start),
                             endAngle: .degrees(start + span * fraction), clockwise: span < 0)
                    context.stroke(p, with: shading, style: .init(lineWidth: diameter * weight, lineCap: .round))
                }
                for period in dial.group.periods {
                    let upper = period == .fiveHours
                    let reading = upper ? dial.short : dial.weekly
                    let start = dial.group.weeklyOnly ? -90.0 : (upper ? 204.0 : 186.0)
                    let span = dial.group.weeklyOnly ? 360.0 : (upper ? 132.0 : -192.0)
                    let ink: Color = colors.dark ? .white : .black
                    let track = ink.opacity(contrast == .increased ? 0.2 : 0.095)
                    arc(start, span, 1, 0.45, 0.074, .color(track))
                    guard let reading, reading.age != .expired else { continue }
                    let color = colors.color(dial.id, reading)
                    var end = color
                    if colors.dark && reading.remaining > 20 && reading.age == .fresh {
                        switch dial.id {
                        case .codex: end = upper ? .mint : Color(red: 0.46, green: 0.94, blue: 0.37)
                        case .gemini: end = upper ? Color(red: 0.45, green: 0.58, blue: 1) : .mint
                        case .partner: end = upper ? .indigo : Color(red: 0.97, green: 0.58, blue: 0.91)
                        }
                    }
                    arc(start, span, reading.remaining / 100, 0.45, 0.074,
                        .linearGradient(Gradient(colors: [color, end]), startPoint: .zero,
                                        endPoint: CGPoint(x: size.width, y: 0)))
                    if let fraction = reading.timeFraction {
                        arc(start, span, fraction, 0.333, 0.032, .color(ink.opacity(contrast == .increased ? 0.65 : 0.36)))
                    }
                }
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
        .help(dial.group.weeklyOnly ? "外环表示本周剩余额度，内环表示距周额度重置的剩余时间。" : "上弧为 5 小时，下弧为 7 天。彩色外弧表示剩余额度，内弧表示距重置的剩余时间。")
        .accessibilityHidden(true)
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
            DialFace(dial: dial, colors: colors)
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
        let summary = value.map {
            $0.age == .expired ? "上轮已结束，上次读数 \($0.stamp)" : "剩余 \($0.label)，\(status)，读数时间 \($0.stamp)"
        } ?? "暂无额度读数"
        return Button {
            if let value { open(value.window) }
        } label: {
            VStack(spacing: horizontal ? 4 : 0) {
                HStack(spacing: 4) {
                    Text(period.tag)
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .frame(width: 30, height: 19)
                        .background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 9, style: .circular))
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .circular).strokeBorder(.primary.opacity(0.16), lineWidth: 0.65))
                    Text(value?.label ?? "—")
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                        .foregroundStyle(tint)
                        .frame(width: 43)
                    Rectangle().fill(.primary.opacity(0.13)).frame(width: 1, height: 13)
                    let showTime = !dial.group.weeklyOnly && value?.age == .stale
                    VStack(alignment: .leading, spacing: 0) {
                        Text(value?.countdown ?? "暂无读数")
                            .font(.system(size: showTime ? 12 : 14, weight: .semibold, design: .rounded))
                            .foregroundStyle(.primary.opacity(0.8))
                        if showTime, let value {
                            Text("上次 " + Formatters.timeOnly.string(from: value.observedAt))
                                .font(.system(size: 9)).foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: 56, alignment: .leading)
                    .padding(.leading, 2)
                }
                .frame(maxWidth: .infinity).frame(height: 25)
                if dial.group.weeklyOnly, let value {
                    HStack(spacing: 4) {
                        Image(systemName: "clock")
                        Text((value.age == .fresh ? "读数 " : "上次读数 ") + value.stamp)
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary).frame(height: 25)
                }
            }
            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.72)
            .opacity(value == nil ? 0.54 : 1)
        }
        .buttonStyle(NavigationRowStyle())
        .help(summary)
        .focused(focus, equals: slot)
        .disabled(value == nil)
        .onHover { inside in
            if inside { hover = slot }
            else if hover == slot { hover = nil }
        }
        .accessibilityLabel("\(dial.id.name)，\(period.name)，\(summary)")
    }
}
