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

    static let action = Color(nsColor: .systemBlue)
    // System orange is intended for graphics. Give small changes stronger text contrast.
    static let decrease = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? .systemOrange : NSColor(srgbRed: 0.66, green: 0.29, blue: 0.02, alpha: 1)
    })
    static let cache = Color(nsColor: .systemIndigo).opacity(0.58)
    static let fresh = Color(nsColor: .systemBlue)
    static let output = Color(nsColor: .systemOrange)

    static func provider(_ p: String) -> Color { p == "codex" ? codex : agy }
    static func providerName(_ p: String) -> String { p == "codex" ? "Codex" : "Antigravity" }

    static func sourceName(_ tag: String) -> String {
        switch tag {
        case "codex": return "Codex"
        case "codex-archived": return "Codex 归档"
        case "ducxMax", "ducxMax-archive": return "Codex 历史"
        case "agy-cli": return "Antigravity CLI"
        default: return "Antigravity"
        }
    }

    static func quota(_ pct: Double, base: Color = codex) -> Color {
        if pct >= 90 { return Color(nsColor: .systemRed) }
        if pct >= 70 { return Color(nsColor: .systemOrange) }
        return base
    }

    static func pace(_ level: QuotaPaceLevel) -> Color {
        switch level {
        case .critical: return Color(nsColor: .systemRed)
        case .fast: return Color(nsColor: .systemOrange)
        case .comfortable: return Color(nsColor: .secondaryLabelColor)
        case .balanced: return Color(nsColor: .secondaryLabelColor)
        }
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

    static let providerDomain = ["Codex", "Antigravity"]
    static let providerRange: [Color] = [codex, agy]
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        Row(configuration: configuration, selected: selected, reduceMotion: reduceMotion)
    }

    private struct Row: View {
        let configuration: ButtonStyle.Configuration
        let selected: Bool
        let reduceMotion: Bool
        @ViewState private var inside = false
        var body: some View {
            configuration.label
                .contentShape(Rectangle())
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(selected ? Color.accentColor.opacity(0.16) :
                        Color.primary.opacity(configuration.isPressed ? 0.12 : (inside ? 0.065 : 0))))
                .onHover { inside = $0 }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: inside)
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
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.07))
                if ratio > 0 {
                    Capsule().fill(color).frame(width: min(geo.size.width, max(1, geo.size.width * CGFloat(ratio))))
                }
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
    let caption: String
    var isPrimary = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Image(systemName: symbol).foregroundStyle(color).accessibilityHidden(true)
                Text(title).foregroundStyle(.secondary)
            }
            .font(.system(size: 12, weight: .medium))
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(value)
                    .font(isPrimary ? .hero : .metric)
                    .monospacedDigit()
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

    var body: some View {
        let tot = min(1, max(0, totalPercent / 100))
        let loc = min(tot, max(0, (localPercent ?? totalPercent) / 100))
        let syn = min(max(0, tot - loc), max(0, syncedPeersPercent / 100))
        let hasUnsynced = (tot - loc - syn) > 0.005
        let hasSynced = syn > 0.005
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.07))
                if tot > 0 {
                    Capsule()
                        .fill((hasUnsynced || hasSynced) ? color.opacity(0.43) : color)
                        .frame(width: max(height, geo.size.width * CGFloat(tot)))
                }
                if (loc + syn) > 0 && hasSynced {
                    Capsule()
                        .fill(color.opacity(0.62))
                        .frame(width: max(height, geo.size.width * CGFloat(loc + syn)))
                }
                if loc > 0 && (hasUnsynced || hasSynced) {
                    Capsule()
                        .fill(color)
                        .frame(width: max(height, geo.size.width * CGFloat(loc)))
                }
            }
        }
        .frame(height: height)
    }
}

struct QuotaRing: View {
    let percent: Double
    var localPercent: Double? = nil
    var syncedPeersPercent: Double = 0
    var baseColor: Color = Palette.codex
    var lineWidth: CGFloat = 9
    var compact = false
    var body: some View {
        let tint = Palette.quota(percent, base: baseColor)
        let tot = CGFloat(min(100, max(0, percent)) / 100)
        let loc = CGFloat(min(Double(tot), max(0, (localPercent ?? percent) / 100)))
        let syn = CGFloat(min(max(0, Double(tot - loc)), max(0, syncedPeersPercent / 100)))
        let hasUnsynced = (tot - loc - syn) > 0.005
        let hasSynced = syn > 0.005
        ZStack {
            Circle().stroke(Color.primary.opacity(0.07), lineWidth: lineWidth)
            if tot > 0 {
                Circle()
                    .trim(from: 0, to: tot)
                    .stroke((hasUnsynced || hasSynced) ? tint.opacity(0.43) : tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            if (loc + syn) > 0 && hasSynced {
                Circle()
                    .trim(from: 0, to: loc + syn)
                    .stroke(tint.opacity(0.62), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            if loc > 0 && (hasUnsynced || hasSynced) {
                Circle()
                    .trim(from: 0, to: loc)
                    .stroke(tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            VStack(spacing: 0) {
                Text(Formatters.percent(percent, digits: 0))
                    .font(.system(size: compact ? 15 : 21, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                if !compact { Text("已使用").font(.caption).foregroundStyle(.secondary) }
            }
        }
    }
}

// The standalone Command Line Tools provide the State property wrapper, but
// some SDKs also expose a same-name macro without its SwiftUI macro plug-in.
typealias ViewState<Value> = SwiftUI.State<Value>
