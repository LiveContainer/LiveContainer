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

/// Dimmed overlay with round actions fanned around the pressed row. Fills the screen, so local == global coordinates.
struct CrowRadialMenu: View {
    let title: String
    let anchor: CGRect
    let actions: [CrowRadialAction]
    let dismiss: () -> Void
    @State private var shown = false

    private let radius: CGFloat = 88

    var body: some View {
        GeometryReader { geo in
            let center = CGPoint(x: min(max(anchor.midX, 110), geo.size.width - 110),
                                 y: min(max(anchor.midY, 160), geo.size.height - 240))
            ZStack {
                Color.black.opacity(0.55).ignoresSafeArea()
                    .onTapGesture { dismiss() }
                Text(title)
                    .font(.crowBody(15, weight: .semibold, relativeTo: .headline))
                    .foregroundColor(.crowTextPrimary)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(Capsule().fill(Color.crowSurface2))
                    .position(center)
                ForEach(Array(actions.enumerated()), id: \.element.id) { i, a in
                    let angle = -Double.pi / 2 + 2 * Double.pi * Double(i) / Double(max(actions.count, 1))
                    Button {
                        dismiss()
                        a.run()
                    } label: {
                        VStack(spacing: 5) {
                            Image(systemName: a.symbol)
                                .font(.system(size: 22, weight: .medium))
                                .foregroundColor(a.tint)
                                .frame(width: 58, height: 58)
                                .background(Circle().fill(Color.crowCard))
                                .overlay(Circle().strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
                            Text(a.label)
                                .font(.crowBody(12, weight: .semibold, relativeTo: .caption))
                                .foregroundColor(.crowTextPrimary)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(a.label)
                    .position(x: center.x + CGFloat(cos(angle)) * radius * (shown ? 1 : 0.2),
                              y: center.y + CGFloat(sin(angle)) * radius * (shown ? 1 : 0.2))
                    .opacity(shown ? 1 : 0)
                }
            }
        }
        .ignoresSafeArea()
        .onAppear { withAnimation(.spring(response: 0.3, dampingFraction: 0.75)) { shown = true } }
        .accessibilityAddTraits(.isModal)
    }
}
