import SwiftUI

enum MonitorMotion {
    static let select = Animation.spring(duration: 0.32, bounce: 0.17)
    static let press = Animation.easeOut(duration: 0.075)
    static let release = Animation.spring(duration: 0.27, bounce: 0.22)
    static let hover = Animation.easeOut(duration: 0.13)
    // NumericText already staggers the individual digits.
    static let digits = Animation.easeOut(duration: 0.23)
    // Progress represents a measurement. It must never overshoot its target.
    static let measure = Animation.timingCurve(0.22, 0.8, 0.26, 1, duration: 0.42)
}

extension View {
    func rollingNumber(_ value: Double?) -> some View {
        modifier(RollingNumber(value: value))
    }

    /// Animate only the incoming content. Menu height and hit targets update immediately.
    func revealPane<Key: Equatable>(on key: Key) -> some View {
        modifier(PaneReveal(key: key))
    }
}

private struct RollingNumber: ViewModifier {
    let value: Double?
    @Environment(\.accessibilityReduceMotion) private var reduced

    func body(content: Content) -> some View {
        content
            .contentTransition(reduced || value == nil ? .identity : .numericText(value: value ?? 0))
            .animation(reduced || value == nil ? nil : MonitorMotion.digits, value: value)
    }
}

private struct PaneReveal<Key: Equatable>: ViewModifier {
    let key: Key
    @Environment(\.accessibilityReduceMotion) private var reduced

    func body(content: Content) -> some View {
        if reduced {
            content
        } else {
            content.keyframeAnimator(initialValue: 1.0, trigger: key) { view, fraction in
                view.opacity(fraction).offset(y: 6 * (1 - fraction))
            } keyframes: { _ in
                MoveKeyframe(0.18)
                LinearKeyframe(1, duration: 0.22, timingCurve: .easeOut)
            }
        }
    }
}

/// A single moving selection behind fixed, independently clickable labels.
struct SlidingPicker<Option: Hashable>: View {
    let title: String
    @Binding var selection: Option
    let options: [Option]
    var compact = false
    let label: (Option) -> String

    @Namespace private var highlight
    @FocusState private var focus: Option?
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.layoutDirection) private var direction

    var body: some View {
        let dark = scheme == .dark
        let active = dark ? Color(red: 0.54, green: 0.80, blue: 1) : Color(red: 0, green: 0.35, blue: 0.74)
        let shape = RoundedRectangle(cornerRadius: compact ? 7 : 9, style: .continuous)
        HStack(spacing: 0) {
            ForEach(options, id: \.self) { option in
                let selected = option == selection
                Button {
                    if !selected { selection = option }
                } label: {
                    Text(label(option))
                        .font(.system(size: compact ? 11.5 : 12.5, weight: .medium))
                        .foregroundStyle(selected ? active : Color.primary.opacity(0.78))
                        .padding(.horizontal, compact ? 7 : 11)
                        .frame(height: compact ? 18 : 23)
                        .contentShape(Rectangle())
                }
                .buttonStyle(NavigationRowStyle(pressedScale: 0.95))
                .focused($focus, equals: option)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .matchedGeometryEffect(id: option, in: highlight)
            }
        }
        .fixedSize()
        .background {
            // Keep the pill alive across selection changes, including mid-flight reversals.
            let pill = RoundedRectangle(cornerRadius: compact ? 5.5 : 7, style: .continuous)
            pill.fill(dark ? Color(white: 0.25) : .white)
                .overlay(pill.strokeBorder(Color.primary.opacity(contrast == .increased ? 0.55 : 0.09),
                                           lineWidth: 0.7))
                .shadow(color: .black.opacity(dark ? 0.28 : 0.13), radius: 1.8, y: 1)
                .matchedGeometryEffect(id: selection, in: highlight, isSource: false)
                .allowsHitTesting(false)
        }
        .padding(2)
        .background(shape.fill(Color.primary.opacity(dark ? 0.075 : 0.065)))
        .animation(reduced ? nil : MonitorMotion.select, value: selection)
        .onKeyPress(keys: [.leftArrow, .rightArrow]) { event in
            guard let index = options.firstIndex(of: focus ?? selection) else { return .ignored }
            let advance = (event.key == .rightArrow) == (direction == .leftToRight)
            let next = index + (advance ? 1 : -1)
            guard options.indices.contains(next) else { return .ignored }
            focus = options[next]
            selection = options[next]
            return .handled
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}
