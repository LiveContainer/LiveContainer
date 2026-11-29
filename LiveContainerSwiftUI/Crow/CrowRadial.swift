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

/// Dimmed overlay with the pressed icon left lit; round actions pop out of the icon and fan to its right. Fills the screen, so local == global coordinates.
struct CrowRadialMenu: View {
    let anchor: CGRect
    let actions: [CrowRadialAction]
    let dismiss: () -> Void
    @State private var shown = false

    private let radius: CGFloat = 84
    private let step = 38.0 // degrees between actions
    private let iconSize: CGFloat = 58

    var body: some View {
        GeometryReader { geo in
            // the row's icon centre; y clamped so the whole fan stays on screen
            let origin = CGPoint(x: anchor.minX + 45,
                                 y: min(max(anchor.midY, 150), geo.size.height - 230))
            let hole = CGRect(x: origin.x - iconSize / 2, y: origin.y - iconSize / 2, width: iconSize, height: iconSize)
            let n = Double(actions.count)
            ZStack {
                // dim everything except the icon
                Path { p in
                    p.addRect(CGRect(origin: .zero, size: geo.size).insetBy(dx: -50, dy: -200))
                    p.addRoundedRect(in: hole, cornerSize: CGSize(width: 13, height: 13))
                }
                .fill(Color.black.opacity(0.6), style: FillStyle(eoFill: true))
                .contentShape(Rectangle())
                .onTapGesture { dismiss() }

                ForEach(Array(actions.enumerated()), id: \.element.id) { i, a in
                    let angle = (Double(i) - (n - 1) / 2) * step * .pi / 180
                    let end = CGPoint(x: origin.x + CGFloat(cos(angle)) * radius,
                                      y: origin.y + CGFloat(sin(angle)) * radius)
                    Button {
                        dismiss()
                        a.run()
                    } label: {
                        VStack(spacing: 4) {
                            Image(systemName: a.symbol)
                                .font(.system(size: 20, weight: .medium))
                                .foregroundColor(a.tint)
                                .frame(width: 46, height: 46)
                                .background(Circle().fill(Color.crowCard))
                                .overlay(Circle().strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
                            Text(a.label)
                                .font(.crowBody(11, weight: .semibold, relativeTo: .caption))
                                .foregroundColor(.crowTextPrimary)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(a.label)
                    .scaleEffect(shown ? 1 : 0.3)
                    .opacity(shown ? 1 : 0)
                    .position(shown ? end : origin)
                    .animation(.spring(response: 0.32, dampingFraction: 0.72).delay(Double(i) * 0.025), value: shown)
                }
            }
        }
        .ignoresSafeArea()
        .onAppear { shown = true }
        .accessibilityAddTraits(.isModal)
    }
}
