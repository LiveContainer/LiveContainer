import SwiftUI
import UIKit

/// Lets a row read its on-screen frame at the moment of a long press (iOS 15 gives no touch location).
final class CrowFrameProbe {
    weak var view: UIView?
    var frame: CGRect { view.map { $0.convert($0.bounds, to: nil) } ?? .zero }
}

private struct CrowFrameProbeView: UIViewRepresentable {
    let probe: CrowFrameProbe
    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.isUserInteractionEnabled = false
        probe.view = v
        return v
    }
    func updateUIView(_ uiView: UIView, context: Context) { probe.view = uiView }
}

extension View {
    /// Long press that reports the view's global frame; runs alongside taps and swipes.
    func crowLongPress(_ action: @escaping (CGRect) -> Void) -> some View { modifier(CrowLongPressFrame(action: action)) }
}

private struct CrowLongPressFrame: ViewModifier {
    let action: (CGRect) -> Void
    @State private var probe = CrowFrameProbe()
    func body(content: Content) -> some View {
        content
            .background(CrowFrameProbeView(probe: probe))
            .simultaneousGesture(LongPressGesture(minimumDuration: 0.4).onEnded { _ in
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                action(probe.frame)
            })
    }
}

struct CrowRadialAction: Identifiable {
    let id = UUID()
    let symbol: String
    let label: String
    let tint: Color
    let run: () -> Void
}

/// Dimmed overlay with round actions branching out of the pressed app's icon. Fills the screen, so local == global coordinates.
struct CrowRadialMenu: View {
    let anchor: CGRect
    let actions: [CrowRadialAction]
    let dismiss: () -> Void
    @State private var shown = false

    private let radius: CGFloat = 100
    private var step: Double { actions.count > 1 ? min(55, 200 / Double(actions.count - 1)) : 0 } // degrees; fan spans up to ±100°

    var body: some View {
        GeometryReader { geo in
            // the row's icon: 16pt card padding + half of the ~68pt icon
            let origin = CGPoint(x: anchor.minX + 50,
                                 y: min(max(anchor.midY, 170), geo.size.height - 250))
            let n = Double(actions.count)
            ZStack {
                Color.black.opacity(0.55).ignoresSafeArea()
                    .onTapGesture { dismiss() }
                ForEach(Array(actions.enumerated()), id: \.element.id) { i, a in
                    // fan opens to the right of the icon, centred on the horizontal
                    let angle = (Double(i) - (n - 1) / 2) * step * .pi / 180
                    let end = CGPoint(x: origin.x + CGFloat(cos(angle)) * radius * (shown ? 1 : 0.2),
                                      y: origin.y + CGFloat(sin(angle)) * radius * (shown ? 1 : 0.2))
                    Path { p in p.move(to: origin); p.addLine(to: end) }
                        .stroke(Color.white.opacity(shown ? 0.22 : 0), lineWidth: 1.5)
                    Button {
                        dismiss()
                        a.run()
                    } label: {
                        VStack(spacing: 5) {
                            Image(systemName: a.symbol)
                                .font(.system(size: 22, weight: .medium))
                                .foregroundColor(a.tint)
                                .frame(width: 52, height: 52)
                                .background(Circle().fill(Color.crowCard))
                                .overlay(Circle().strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
                            Text(a.label)
                                .font(.crowBody(12, weight: .semibold, relativeTo: .caption))
                                .foregroundColor(.crowTextPrimary)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(a.label)
                    .position(end)
                    .opacity(shown ? 1 : 0)
                }
                Circle().strokeBorder(Color.white.opacity(0.5), lineWidth: 2)
                    .frame(width: 76, height: 76)
                    .position(origin)
                    .allowsHitTesting(false)
            }
        }
        .ignoresSafeArea()
        .onAppear { withAnimation(.spring(response: 0.3, dampingFraction: 0.75)) { shown = true } }
        .accessibilityAddTraits(.isModal)
    }
}
