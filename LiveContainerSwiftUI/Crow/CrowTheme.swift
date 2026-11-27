import SwiftUI

extension Color {
    init(crowHex hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }

    static let crowBG = Color(crowHex: 0x1B2838)
    static let crowPanel = Color(crowHex: 0x16202D)
    static let crowBlue = Color(crowHex: 0x1A9FFF)
    static let crowText = Color(crowHex: 0xC7D5E0)
    static let crowDim = Color(crowHex: 0x8F98A0)
    static let crowGreen = Color(crowHex: 0x75B022)
}

/// Steam-like flat gradient button.
struct CrowButton: ButtonStyle {
    enum Kind { case play, install, plain }
    var kind: Kind
    @Environment(\.isEnabled) private var isEnabled

    private var gradient: LinearGradient {
        let colors: [Color]
        switch kind {
        case .play: colors = [Color(crowHex: 0x75B022), Color(crowHex: 0x588A1B)]
        case .install: colors = [Color(crowHex: 0x47BFFF), Color(crowHex: 0x1A44C2)]
        case .plain: colors = [Color(crowHex: 0x3D4450), Color(crowHex: 0x3D4450)]
        }
        return LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing)
    }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundColor(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background(gradient)
            .clipShape(RoundedRectangle(cornerRadius: 3))
            .opacity(configuration.isPressed || !isEnabled ? 0.5 : 1)
    }
}

struct CrowIconView: View {
    let url: URL?
    var size: CGFloat = 56

    var body: some View {
        AsyncImage(url: url) { image in
            image.resizable().scaledToFill()
        } placeholder: {
            Color.crowPanel.overlay(Image(systemName: "app.dashed").foregroundColor(.crowDim))
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
    }
}

extension View {
    /// Navy list background and panel-coloured nav bar (iOS 16+; iOS 15 keeps the system dark style).
    @ViewBuilder
    func crowChrome() -> some View {
        if #available(iOS 16.0, *) {
            self
                .scrollContentBackground(.hidden)
                .background(Color.crowBG)
                .toolbarBackground(Color.crowPanel, for: .navigationBar)
                .toolbarBackground(.visible, for: .navigationBar)
        } else {
            self.background(Color.crowBG)
        }
    }
}
