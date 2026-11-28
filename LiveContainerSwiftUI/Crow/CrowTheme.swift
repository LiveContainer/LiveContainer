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
    static let crowTop = Color(crowHex: 0x171A21)
    static let crowLine = Color(crowHex: 0x2A3F55)
}

/// Corner radius for cards, buttons, inputs and screenshots; only status pills are capsules.
let crowRadius: CGFloat = 8

/// Steam-like flat button. `compact` is the small row button (still a 44pt tap target).
struct CrowButton: ButtonStyle {
    enum Kind { case play, install, plain }
    var kind: Kind
    var compact = false
    @Environment(\.isEnabled) private var isEnabled

    private var gradient: LinearGradient {
        let colors: [Color]
        switch kind {
        case .play: colors = [Color(crowHex: 0x75B022), Color(crowHex: 0x588A1B)]
        case .install: colors = [Color.crowBlue, Color.crowBlue]
        case .plain: colors = [Color.crowLine, Color.crowLine]
        }
        return LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing)
    }

    func makeBody(configuration: Configuration) -> some View {
        Group {
            if compact {
                configuration.label
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(gradient)
                    .clipShape(RoundedRectangle(cornerRadius: crowRadius, style: .continuous))
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            } else {
                configuration.label
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 24)
                    .padding(.vertical, 12)
                    .background(gradient)
                    .clipShape(RoundedRectangle(cornerRadius: crowRadius, style: .continuous))
            }
        }
        .foregroundColor(.white)
        .opacity(configuration.isPressed || !isEnabled ? 0.5 : 1)
    }
}

/// Status chip: the only capsule shape in Crow.
struct CrowPill: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundColor(color)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(color.opacity(0.18)))
            .fixedSize()
    }
}

/// Caps, tracked section label ("UPDATES - 1").
struct CrowCaps: View {
    let text: String

    var body: some View {
        Text(text.uppercased())
            .font(.caption.weight(.semibold))
            .kerning(1.2)
            .foregroundColor(.crowDim)
    }
}

/// 1pt divider.
struct CrowHairline: View {
    var body: some View {
        Color.crowLine.frame(height: 1)
    }
}

/// Hero stand-in when the manifest has none: gradient hued from the app name, plus the icon.
struct CrowHeroPlaceholder: View {
    let app: CrowAppEntry

    private var hue: Double {
        // djb2: String.hashValue changes every launch
        let hash = app.name.utf8.reduce(UInt32(5381)) { ($0 &* 33) &+ UInt32($1) }
        return Double(hash % 360) / 360
    }

    var body: some View {
        LinearGradient(colors: [Color(hue: hue, saturation: 0.45, brightness: 0.45),
                                Color(hue: hue, saturation: 0.55, brightness: 0.18)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay(CrowIconView(url: app.icon, size: 96))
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
                .toolbarBackground(Color.crowTop, for: .navigationBar)
                .toolbarBackground(.visible, for: .navigationBar)
        } else {
            self.background(Color.crowBG)
        }
    }

    /// Flat full-width List row on the page background.
    func crowRow(_ background: Color = .crowBG) -> some View {
        self
            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
            .listRowSeparator(.hidden)
            .listRowBackground(background)
    }
}
