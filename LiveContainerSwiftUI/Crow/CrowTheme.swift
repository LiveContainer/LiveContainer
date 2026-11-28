import SwiftUI

extension Color {
    init(crowHex hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }

    /// Page background runs from crowBG (top) to crowBGBottom.
    static let crowBG = Color(crowHex: 0x1B2838)
    static let crowBGBottom = Color(crowHex: 0x101822)
    static let crowCard = Color(crowHex: 0x1E2C3D)
    static let crowCardEdge = Color(crowHex: 0x2A3A4C)
    /// Download bar and other docked surfaces.
    static let crowPanel = Color(crowHex: 0x162535)
    /// Empty part of progress tracks.
    static let crowTrack = Color(crowHex: 0x0C1520)
    static let crowBlue = Color(crowHex: 0x1A9FFF)
    static let crowText = Color(crowHex: 0xC7D5E0)
    static let crowDim = Color(crowHex: 0x8F98A0)
    /// Play / Installed: fresh emerald, gradient crowGreen -> crowGreenDark (leading to trailing).
    static let crowGreen = Color(crowHex: 0x4CC38A)
    static let crowGreenDark = Color(crowHex: 0x2E9A6B)
    /// Hairlines inside cards.
    static let crowLine = Color(crowHex: 0x304052)
}

/// Cards.
let crowCardRadius: CGFloat = 14
/// Buttons, inputs, thumbnails and screenshots; only status pills are capsules.
let crowRadius: CGFloat = 10

/// Gradient button with a 10pt corner. `compact` is the small card button (32pt tall, 44pt tap target).
struct CrowButton: ButtonStyle {
    enum Kind { case play, install, tinted, plain }
    var kind: Kind
    var compact = false
    @Environment(\.isEnabled) private var isEnabled

    private var colors: (top: Color, bottom: Color, text: Color) {
        switch kind {
        case .play: return (.crowGreen, .crowGreenDark, .white)
        case .install: return (.crowBlue, Color(crowHex: 0x0879C8), .white)
        case .tinted: return (Color(crowHex: 0x294862), Color(crowHex: 0x243F57), Color(crowHex: 0x83CEFF))
        case .plain: return (Color(crowHex: 0x2B4054), Color(crowHex: 0x24384B), Color(crowHex: 0x9EB4C7))
        }
    }

    func makeBody(configuration: Configuration) -> some View {
        let c = colors
        // play runs leading to trailing; the others are a subtle top-down sheen
        let gradient = kind == .play
            ? LinearGradient(colors: [c.top, c.bottom], startPoint: .leading, endPoint: .trailing)
            : LinearGradient(colors: [c.top, c.bottom], startPoint: .top, endPoint: .bottom)
        return Group {
            if compact {
                configuration.label
                    .font(.subheadline.weight(.bold))
                    .lineLimit(1)
                    .padding(.horizontal, 16)
                    .frame(minWidth: 86, minHeight: 32)
                    .background(gradient)
                    .clipShape(RoundedRectangle(cornerRadius: crowRadius, style: .continuous))
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            } else {
                configuration.label
                    .font(.headline)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, minHeight: 42)
                    .background(gradient)
                    .clipShape(RoundedRectangle(cornerRadius: crowRadius, style: .continuous))
            }
        }
        .foregroundColor(c.text)
        .opacity(configuration.isPressed ? 0.6 : (isEnabled ? 1 : 0.75))
    }
}

/// Status chip: the only capsule shape in Crow.
struct CrowPill: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.caption.weight(.medium))
            .foregroundColor(color)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(color.opacity(0.18)))
            .fixedSize()
    }
}

/// Section title with a count on the right ("Updates ... 1").
struct CrowSectionHeader: View {
    let title: String
    var count: Int? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.title3.bold()).foregroundColor(.white)
            Spacer()
            if let count {
                Text("\(count)").font(.caption.weight(.medium)).foregroundColor(.crowDim)
            }
        }
    }
}

/// Hairline inside a card.
struct CrowHairline: View {
    var body: some View {
        Color.crowLine.frame(height: 0.5)
    }
}

/// Thin progress track; `value` nil shows the indeterminate pulse (Authenticating).
struct CrowProgressLine: View {
    let value: Double?
    var height: CGFloat = 3
    @State private var phase = false

    var body: some View {
        GeometryReader { geo in
            if let value {
                ZStack(alignment: .leading) {
                    Color.crowTrack
                    Color.crowBlue.frame(width: geo.size.width * value)
                }
            } else {
                ZStack(alignment: .leading) {
                    Color(crowHex: 0x1378B9)
                    LinearGradient(colors: [Color(crowHex: 0x1378B9), Color(crowHex: 0x68C6FF), Color(crowHex: 0x1378B9)],
                                   startPoint: .leading, endPoint: .trailing)
                        .frame(width: geo.size.width * 0.5)
                        .offset(x: phase ? geo.size.width : -geo.size.width * 0.5)
                }
                .clipped()
                .onAppear {
                    withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: false)) { phase = true }
                }
            }
        }
        .frame(height: height)
        .clipShape(RoundedRectangle(cornerRadius: height / 2, style: .continuous))
    }
}

/// Hero stand-in when the manifest has none: gradient hued from the app name.
struct CrowHeroPlaceholder: View {
    let app: CrowAppEntry

    private var hue: Double {
        // djb2: String.hashValue changes every launch
        let hash = app.name.utf8.reduce(UInt32(5381)) { ($0 &* 33) &+ UInt32($1) }
        return Double(hash % 360) / 360
    }

    var body: some View {
        LinearGradient(colors: [Color(hue: hue, saturation: 0.45, brightness: 0.55),
                                Color(hue: hue, saturation: 0.55, brightness: 0.22)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

/// App icon in the iOS squircle; a neutral tile with the app's initial while loading or missing.
struct CrowIconView: View {
    let url: URL?
    var name = ""
    var size: CGFloat = 56

    var body: some View {
        AsyncImage(url: url) { image in
            image.resizable().scaledToFill()
        } placeholder: {
            LinearGradient(colors: [Color(crowHex: 0x2B4054), Color(crowHex: 0x1A2A3A)], startPoint: .top, endPoint: .bottom)
                .overlay(Text(name.prefix(1).uppercased())
                    .font(.system(size: size * 0.42, weight: .bold, design: .rounded))
                    .foregroundColor(.crowDim))
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
        .accessibilityHidden(true)
    }
}

/// Navy-to-ink page background.
struct CrowBackground: View {
    var body: some View {
        LinearGradient(colors: [.crowBG, .crowBGBottom], startPoint: .top, endPoint: .bottom).ignoresSafeArea()
    }
}

extension View {
    /// Card surface: 14pt continuous corners, thin edge, 16pt padding.
    func crowCard(padding: CGFloat = 16) -> some View {
        self
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: crowCardRadius, style: .continuous).fill(Color.crowCard))
            .overlay(RoundedRectangle(cornerRadius: crowCardRadius, style: .continuous).stroke(Color.crowCardEdge, lineWidth: 0.6))
    }

    /// Gradient page background behind lists; `transparentBar` lets a hero run under the nav bar (iOS 16+).
    @ViewBuilder
    func crowChrome(transparentBar: Bool = false) -> some View {
        if #available(iOS 16.0, *) {
            self
                .scrollContentBackground(.hidden)
                .background(CrowBackground())
                .toolbarBackground(Color.crowBG, for: .navigationBar)
                .toolbarBackground(transparentBar ? .hidden : .visible, for: .navigationBar)
        } else {
            self.background(CrowBackground())
        }
    }

    /// List row holding a card (or header) on the page background, 16pt gutters.
    func crowRow(top: CGFloat = 0, bottom: CGFloat = 12) -> some View {
        self
            .listRowInsets(EdgeInsets(top: top, leading: 16, bottom: bottom, trailing: 16))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }
}
