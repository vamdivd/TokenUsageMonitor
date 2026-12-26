import SwiftUI
import AppKit

// MARK: - Palette

enum Palette {
    static let codex = Color(nsColor: .systemIndigo)
    static let agy = Color(nsColor: .systemTeal)
    static let partner = Color(nsColor: .systemPurple)
    static let cache = Color(nsColor: .systemIndigo).opacity(0.38)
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
    static let hero = Font.system(size: 34, weight: .semibold, design: .rounded)
    static let metric = Font.system(size: 26, weight: .semibold, design: .rounded)
    static let cardTitle = Font.system(size: 13, weight: .semibold)
}

// MARK: - Components

struct CardBackground: ViewModifier {
    var padding: CGFloat = 16
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.primary.opacity(0.035))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.07), lineWidth: 1)
            )
    }
}

extension View {
    func card(padding: CGFloat = 16) -> some View { modifier(CardBackground(padding: padding)) }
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
                Capsule()
                    .fill(color)
                    .frame(width: max(height, geo.size.width * CGFloat(min(1, max(0, ratio)))))
            }
        }
        .frame(height: height)
    }
}

struct MetricTile: View {
    let title: String
    let value: String
    let caption: String
    var valueColor: Color = .primary

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.metric)
                .monospacedDigit()
                .foregroundStyle(valueColor)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(caption)
                .font(.system(size: 12))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
        }
        .card()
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
                        .fill((hasUnsynced || hasSynced) ? color.opacity(0.26) : color)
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
                    .stroke((hasUnsynced || hasSynced) ? tint.opacity(0.26) : tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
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
                Text("\(Int(percent.rounded()))%")
                    .font(.system(size: 20, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                Text("已使用")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
        }
    }
}
