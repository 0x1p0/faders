import AppKit
import SwiftUI

/// A compact horizontal fader with an integrated level meter, an optional boost zone past unity,
/// magnetic snapping to unity, double-click to reset, and scroll-wheel fine tuning.
struct FaderSlider: View {
    @Binding var value: Float
    var range: ClosedRange<Float> = 0...1
    /// The 100 % mark. When it sits below `range.upperBound`, the remainder is drawn as a boost zone.
    var unity: Float = 1
    /// Meter position, 0…1.
    var level: Float = 0
    var isMuted = false
    var isEnabled = true
    var onEditingChanged: (Bool) -> Void = { _ in }

    @State private var isHovering = false
    @State private var isDragging = false
    @State private var scrollMonitor: Any?

    private let knob: CGFloat = 14
    private var trackHeight: CGFloat { isHovering || isDragging ? 6 : 4 }
    private var span: Float { range.upperBound - range.lowerBound }
    private var hasBoost: Bool { unity < range.upperBound }

    var body: some View {
        GeometryReader { geo in
            let usable = max(geo.size.width - knob, 1)
            let fraction = CGFloat((min(max(value, range.lowerBound), range.upperBound) - range.lowerBound) / span)
            let unityFraction = CGFloat((unity - range.lowerBound) / span)
            let knobX = usable * fraction
            let fillWidth = knobX + knob / 2

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.11))
                    .frame(height: trackHeight)

                Rectangle()
                    .fill(fillStyle(unityFraction: unityFraction, width: geo.size.width))
                    .frame(width: geo.size.width, height: trackHeight)
                    .mask(alignment: .leading) {
                        Capsule().frame(width: max(fillWidth, trackHeight), height: trackHeight)
                    }

                // Live level, riding inside the fill: it can never outrun the fader position.
                Capsule()
                    .fill(Color.white.opacity(isMuted ? 0.14 : 0.3))
                    .frame(width: max(0, fillWidth * CGFloat(level)), height: trackHeight)
                    .opacity(level > 0.005 ? 1 : 0)

                if hasBoost {
                    Capsule()
                        .fill(Color.primary.opacity(fraction >= unityFraction ? 0.45 : 0.22))
                        .frame(width: 2, height: trackHeight + 6)
                        .offset(x: knob / 2 + usable * unityFraction - 1)
                }

                Circle()
                    .fill(Color.white)
                    .overlay(Circle().strokeBorder(Color.black.opacity(0.12), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.28), radius: isDragging ? 3 : 1.5, y: 0.5)
                    .frame(width: knob, height: knob)
                    .scaleEffect(isDragging ? 1.12 : 1)
                    .offset(x: knobX)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        guard isEnabled else { return }
                        if !isDragging {
                            isDragging = true
                            onEditingChanged(true)
                        }
                        let raw = range.lowerBound + Float((drag.location.x - knob / 2) / usable) * span
                        set(raw)
                    }
                    .onEnded { _ in
                        isDragging = false
                        onEditingChanged(false)
                    }
            )
            .simultaneousGesture(TapGesture(count: 2).onEnded { if isEnabled { value = unity } })
        }
        .frame(height: 16)
        .opacity(isEnabled ? 1 : 0.4)
        .animation(.easeOut(duration: 0.12), value: isHovering)
        .animation(.spring(response: 0.25, dampingFraction: 0.7), value: isDragging)
        .onHover { hovering in
            isHovering = hovering
            hovering ? installScrollMonitor() : removeScrollMonitor()
        }
        .onDisappear(perform: removeScrollMonitor)
        .accessibilityElement()
        .accessibilityLabel("Volume")
        .accessibilityValue("\(Int((value * 100).rounded())) percent")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: set(value + 0.05, snap: false)
            case .decrement: set(value - 0.05, snap: false)
            @unknown default: break
            }
        }
    }

    private func fillStyle(unityFraction: CGFloat, width: CGFloat) -> LinearGradient {
        if isMuted || !isEnabled {
            return LinearGradient(colors: [Color.secondary.opacity(0.55)], startPoint: .leading, endPoint: .trailing)
        }
        guard hasBoost else {
            return LinearGradient(colors: [Color.accentColor.opacity(0.85), Color.accentColor], startPoint: .leading, endPoint: .trailing)
        }
        return LinearGradient(
            stops: [
                .init(color: Color.accentColor.opacity(0.85), location: 0),
                .init(color: Color.accentColor, location: unityFraction),
                .init(color: Color.orange, location: min(1, unityFraction + 0.06)),
                .init(color: Color(red: 1, green: 0.32, blue: 0.3), location: 1),
            ],
            startPoint: .leading,
            endPoint: .trailing
        )
    }

    private func set(_ raw: Float, snap: Bool = true) {
        var next = min(max(raw, range.lowerBound), range.upperBound)
        if snap, hasBoost, abs(next - unity) < span * 0.025 { next = unity }
        if next == unity, value != unity, hasBoost {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        if next != value { value = next }
    }

    // MARK: Scroll wheel

    private func installScrollMonitor() {
        guard scrollMonitor == nil else { return }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            guard isEnabled else { return event }
            let dominant = abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) ? event.scrollingDeltaY : -event.scrollingDeltaX
            var delta = Float(dominant) * (event.hasPreciseScrollingDeltas ? 0.0035 : 0.04)
            if event.isDirectionInvertedFromDevice { delta = -delta }
            set(value + delta * span, snap: false)
            return nil
        }
    }

    private func removeScrollMonitor() {
        if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
        scrollMonitor = nil
    }
}
