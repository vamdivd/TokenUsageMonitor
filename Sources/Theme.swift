import SwiftUI
import AppKit

// MARK: - Palette

enum Palette {
    private static func accent(_ light: NSColor, _ dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        })
    }

    static let codex = accent(
        NSColor(srgbRed: 0, green: 0.44, blue: 0.26, alpha: 1),
        NSColor(srgbRed: 0.32, green: 0.93, blue: 0.64, alpha: 1))
    static let agy = accent(
        NSColor(srgbRed: 0, green: 0.36, blue: 0.73, alpha: 1),
        NSColor(srgbRed: 0.36, green: 0.71, blue: 1, alpha: 1))
    static let partner = accent(
        NSColor(srgbRed: 0.44, green: 0.20, blue: 0.75, alpha: 1),
        NSColor(srgbRed: 0.78, green: 0.65, blue: 1, alpha: 1))
    static let claude = accent(
        NSColor(srgbRed: 0.78, green: 0.32, blue: 0.14, alpha: 1),
        NSColor(srgbRed: 0.96, green: 0.58, blue: 0.39, alpha: 1))
    static let geminiCLI = accent(
        NSColor(srgbRed: 0.02, green: 0.49, blue: 0.57, alpha: 1),
        NSColor(srgbRed: 0.34, green: 0.85, blue: 0.91, alpha: 1))

    static let action = Color(nsColor: .systemBlue)
    // System orange is intended for graphics. Give small changes stronger text contrast.
    static let decrease = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? .systemOrange : NSColor(srgbRed: 0.66, green: 0.29, blue: 0.02, alpha: 1)
    })
    static let cache = Color(nsColor: .systemIndigo).opacity(0.58)
    static let fresh = Color(nsColor: .systemBlue)
    static let output = Color(nsColor: .systemOrange)

    static func provider(_ p: String) -> Color {
        switch p {
        case "codex": return codex
        case "claude": return claude
        case "gemini-cli": return geminiCLI
        default: return agy
        }
    }

    static func providerName(_ p: String) -> String {
        switch p {
        case "codex": return "Codex"
        case "claude": return "Claude Code"
        case "gemini-cli": return "Gemini CLI"
        default: return "Antigravity"
        }
    }

    static func sourceName(_ tag: String) -> String {
        switch tag {
        case "codex": return "Codex"
        case "codex-archived": return "Codex 归档"
        case "ducxMax", "ducxMax-archive": return "Codex 历史"
        case "agy-cli": return "Antigravity CLI"
        case "claude-code": return "Claude Code"
        case "claude-subagent": return "Claude 子代理"
        case "gemini-cli": return "Gemini CLI"
        case "gemini-cli-subagent": return "Gemini CLI 子代理"
        default: return "Antigravity"
        }
    }

    static func quota(_ pct: Double, base: Color = codex) -> Color {
        if pct >= 90 { return Color(nsColor: .systemRed) }
        if pct >= 70 { return Color(nsColor: .systemOrange) }
        return base
    }

    // Neutral backgrounds leave system colors free for actions and chart series.
    static let canvas = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(white: 0.105, alpha: 1)
            : NSColor(srgbRed: 0.956, green: 0.959, blue: 0.970, alpha: 1)
    })
    static let surface = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(white: 0.158, alpha: 1) : .white
    })
    static let separator = Color(nsColor: .separatorColor)

    static let providerDomain = ["Codex", "Antigravity", "Claude Code", "Gemini CLI"]
    static let providerRange: [Color] = [codex, agy, claude, geminiCLI]
    static let typeDomain = ["缓存读取", "新增输入", "输出"]
    static let typeRange: [Color] = [cache, fresh, output]
    static let nonCachedDomain = ["新增输入", "输出"]
    static let nonCachedRange: [Color] = [fresh, output]

    static let modelPalette: [Color] = [
        Color(nsColor: .systemIndigo),
        Color(nsColor: .systemTeal),
        Color(nsColor: .systemPurple),
        Color(nsColor: .systemBlue),
        Color(nsColor: .systemOrange)
    ]
}

// MARK: - Typography

extension Font {
    static let hero = Font.system(size: 36, weight: .bold, design: .rounded)
    static let metric = Font.system(size: 24, weight: .semibold, design: .rounded)
    static let cardTitle = Font.system(size: 15, weight: .semibold)
}

// MARK: - Components

struct CardBackground: ViewModifier {
    var padding: CGFloat = 18
    @Environment(\.colorSchemeContrast) private var contrast
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 17, style: .continuous)
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(Palette.surface))
            .overlay(shape.strokeBorder(Palette.separator.opacity(contrast == .increased ? 1 : 0.35), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.035), radius: 3, y: 1)
    }
}

extension View {
    func card(padding: CGFloat = 18) -> some View { modifier(CardBackground(padding: padding)) }
}

struct NavigationRowStyle: ButtonStyle {
    var selected: Bool = false
    var pressedScale: CGFloat = 0.983
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        Row(configuration: configuration, selected: selected, pressedScale: pressedScale, reduceMotion: reduceMotion)
    }

    private struct Row: View {
        let configuration: ButtonStyle.Configuration
        let selected: Bool
        let pressedScale: CGFloat
        let reduceMotion: Bool
        @Environment(\.isEnabled) private var enabled
        @ViewState private var inside = false
        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
            let pressed = enabled && configuration.isPressed
            configuration.label
                .background(shape.fill(Color.primary.opacity(pressed ? 0.12 : (inside && enabled && !selected ? 0.06 : 0))))
                .scaleEffect(pressed && !reduceMotion ? pressedScale : 1)
                .animation(reduceMotion ? nil : (pressed ? MonitorMotion.press : MonitorMotion.release), value: pressed)
                .background(shape.fill(Color.accentColor.opacity(selected ? 0.16 : 0)))
                .contentShape(Rectangle())
                .onHover { inside = $0 }
                .animation(reduceMotion ? nil : MonitorMotion.hover, value: inside)
                .accessibilityAddTraits(selected ? .isSelected : [])
        }
    }
}

struct Dot: View {
    let color: Color
    var size: CGFloat = 8
    var body: some View {
        Circle().fill(color).frame(width: size, height: size)
    }
}

struct ProviderDots: View {
    let providers: [String]
    var body: some View {
        HStack(spacing: 4) {
            ForEach(providers, id: \.self) { p in
                Dot(color: Palette.provider(p), size: 7)
                    .help(Palette.providerName(p))
            }
        }
    }
}

struct InlineBar: View {
    let ratio: Double
    var color: Color = Palette.codex
    var height: CGFloat = 4
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.07))
                Capsule().fill(color)
                    .frame(width: ratio > 0 ? min(geo.size.width, max(1, geo.size.width * CGFloat(ratio))) : 0)
                    .animation(reduced ? nil : MonitorMotion.measure, value: ratio)
            }
        }
        .frame(height: height)
    }
}

struct UsageMetric: View {
    let title: String
    let symbol: String
    let color: Color
    let value: String
    var number: Double? = nil
    let caption: String
    var isPrimary = false
    var trailingAccessory: AnyView? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Image(systemName: symbol).foregroundStyle(color).accessibilityHidden(true)
                Text(title).foregroundStyle(.secondary)
                if let trailingAccessory {
                    trailingAccessory
                }
            }
            .font(.system(size: 12, weight: .medium))
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(value)
                    .font(isPrimary ? .hero : .metric)
                    .monospacedDigit()
                    .rollingNumber(number)
                    .minimumScaleFactor(0.65)
                    .lineLimit(1)
                if isPrimary {
                    Text("Token").font(.callout).foregroundStyle(.secondary)
                }
            }
            .frame(height: 40, alignment: .leading)
            Text(caption)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct CardHeader<Trailing: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.cardTitle)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            trailing()
        }
    }
}

extension CardHeader where Trailing == EmptyView {
    init(title: String, subtitle: String? = nil) {
        self.title = title
        self.subtitle = subtitle
        self.trailing = { EmptyView() }
    }
}

struct LegendItem: View {
    let title: String
    let color: Color
    var body: some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 8, height: 8)
            Text(title).font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }
}

struct SplitQuotaBar: View {
    let totalPercent: Double
    var localPercent: Double? = nil
    var syncedPeersPercent: Double = 0
    var color: Color = Palette.codex
    var height: CGFloat = 6

    @Environment(\.accessibilityReduceMotion) private var reduced
    @ViewState private var appeared = false

    var body: some View {
        let fill = QuotaFill(totalPercent: totalPercent, localPercent: localPercent, syncedPeersPercent: syncedPeersPercent)
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.07))
                segment(fill.total, in: geo.size.width, opacity: fill.split ? 0.43 : 1)
                segment(fill.known, in: geo.size.width, opacity: fill.hasSynced ? 0.62 : 0)
                segment(fill.local, in: geo.size.width, opacity: fill.split ? 1 : 0)
            }
            .animation(reduced ? nil : MonitorMotion.measure, value: fill)
            .animation(reduced ? nil : MonitorMotion.measure, value: appeared)
        }
        .frame(height: height)
        .onAppear { appeared = true }
    }

    private func segment(_ end: Double, in width: CGFloat, opacity: Double) -> some View {
        let length = end > 0 ? min(width, max(height, width * end)) : 0
        return Capsule().fill(color.opacity(opacity))
            .frame(width: appeared || reduced ? length : 0)
    }
}

struct QuotaRing: View {
    let percent: Double
    var localPercent: Double? = nil
    var syncedPeersPercent: Double = 0
    var baseColor: Color = Palette.codex
    var lineWidth: CGFloat = 9
    var compact = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let tint = Palette.quota(percent, base: baseColor)
        let fill = QuotaFill(totalPercent: percent, localPercent: localPercent, syncedPeersPercent: syncedPeersPercent)
        ZStack {
            Circle().stroke(Color.primary.opacity(0.07), lineWidth: lineWidth)
            ZStack {
                arc(fill.total, tint.opacity(fill.split ? 0.43 : 1))
                arc(fill.known, tint.opacity(fill.hasSynced ? 0.62 : 0))
                arc(fill.local, tint.opacity(fill.split ? 1 : 0))
            }
            .rotationEffect(.degrees(-90))
            .animation(reduced ? nil : MonitorMotion.measure, value: fill)
            VStack(spacing: 0) {
                Text(Formatters.percent(percent, digits: 0))
                    .font(.system(size: compact ? 15 : 21, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .rollingNumber(percent)
                if !compact { Text("已使用").font(.caption).foregroundStyle(.secondary) }
            }
        }
    }

    private func arc(_ end: Double, _ tint: Color) -> some View {
        Circle().trim(from: 0, to: end)
            .stroke(tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
    }
}

// The standalone Command Line Tools provide the State property wrapper, but
// some SDKs also expose a same-name macro without its SwiftUI macro plug-in.
typealias ViewState<Value> = SwiftUI.State<Value>
