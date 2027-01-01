import SwiftUI

private typealias LocalState<Value> = SwiftUI.State<Value>

@MainActor enum Motion {
    static let feedback = Animation.easeOut(duration: 0.15)
    static let change = Animation.easeInOut(duration: 0.18)
    static let layout = Animation.smooth(duration: 0.24)
    static let arrival = AnyTransition.opacity.combined(with: .offset(y: 8))
}

private struct MotionChange<Value: Equatable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduced
    let value: Value
    let animation: Animation

    func body(content: Content) -> some View {
        content.animation(reduced ? nil : animation, value: value)
    }
}

extension View {
    func motion<Value: Equatable>(_ value: Value, _ animation: Animation = Motion.change) -> some View {
        modifier(MotionChange(value: value, animation: animation))
    }
}

struct NavigationButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduced
    @LocalState private var hover = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Color.primary.opacity(hover ? 0.055 : 0), in: .rect(cornerRadius: 8))
            .scaleEffect(configuration.isPressed && !reduced ? 0.98 : 1)
            .onHover { hover = $0 }
            .motion(hover, Motion.feedback)
            .motion(configuration.isPressed, Motion.feedback)
    }
}

struct SearchDots: View {
    @Environment(\.accessibilityReduceMotion) private var reduced

    #if DEBUG
    @ObservedObject private var injection = HotReload.shared
    #endif

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduced)) { time in
            HStack(spacing: 3) {
                ForEach(0..<3, id: \.self) { i in
                    let phase = time.date.timeIntervalSinceReferenceDate - Double(i) * 0.15
                    let lift = reduced ? 0 : max(0, sin(phase * 2 * .pi))
                    Circle().frame(width: 4, height: 4)
                        .offset(y: -3 * lift).opacity(0.5 + 0.5 * lift)
                }
            }
        }.accessibilityHidden(true)
    }
}

private struct ReviewEntrance: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduced
    @LocalState private var shown = false
    let delay: Double

    func body(content: Content) -> some View {
        content
            .opacity(shown || reduced ? 1 : 0)
            .offset(y: shown || reduced ? 0 : 6)
            .onAppear {
                withAnimation(reduced ? nil : Motion.change.delay(delay)) { shown = true }
            }
    }
}

extension View {
    func reviewEntrance(delay: Double) -> some View {
        modifier(ReviewEntrance(delay: delay))
    }
}
