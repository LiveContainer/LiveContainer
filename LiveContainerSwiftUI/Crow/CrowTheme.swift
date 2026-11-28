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
    static let crowCard = Color(crowHex: 0x223246)
    static let crowCardEdge = Color(crowHex: 0x2E4157)
    /// Download bar and other docked surfaces.
    static let crowPanel = Color(crowHex: 0x162535)
    /// Empty part of progress tracks.
    static let crowTrack = Color(crowHex: 0x0C1520)
    static let crowBlue = Color(crowHex: 0x1A9FFF)
    static let crowText = Color(crowHex: 0xC7D5E0)
    static let crowDim = Color(crowHex: 0x8F98A0)
    /// Play / Installed: saturated emerald (not Steam's yellow-green), gradient crowGreen -> crowGreenDark top to bottom.
    static let crowGreen = Color(crowHex: 0x3FBF6A)
    static let crowGreenDark = Color(crowHex: 0x1F8F47)
    /// Green text on an 18% green fill (pills): 4.7:1 on a card, crowGreen alone is 4.0:1.
    static let crowGreenText = Color(crowHex: 0x5AD283)
    static let crowWarning = Color(crowHex: 0xFFB454)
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
        // deeper than crowGreen so white text reads: ~3.1:1 at the top, >=4.5:1 mid-gradient (17pt semibold is large text)
        case .play: return (Color(crowHex: 0x2BA358), Color(crowHex: 0x1B7A3E), .white)
        case .install: return (.crowBlue, Color(crowHex: 0x0879C8), .white)
        case .tinted: return (Color(crowHex: 0x294862), Color(crowHex: 0x243F57), Color(crowHex: 0x83CEFF))
        case .plain: return (Color(crowHex: 0x2B4054), Color(crowHex: 0x24384B), Color(crowHex: 0x9EB4C7))
        }
    }

    func makeBody(configuration: Configuration) -> some View {
        let c = colors
        let gradient = LinearGradient(colors: [c.top, c.bottom], startPoint: .top, endPoint: .bottom)
        // white on the green needs a 1pt drop shadow to stay legible
        let label = configuration.label.shadow(color: kind == .play ? .black.opacity(0.25) : .clear, radius: 0, y: 1)
        return Group {
            if compact {
                label
                    .font(.subheadline.weight(.bold))
                    .lineLimit(1)
                    .padding(.horizontal, 16)
                    .frame(minWidth: 86, minHeight: 32)
                    .background(gradient)
                    .clipShape(RoundedRectangle(cornerRadius: crowRadius, style: .continuous))
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            } else {
                label
                    .font(.system(size: 17, weight: .semibold))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(gradient)
                    .clipShape(RoundedRectangle(cornerRadius: crowRadius, style: .continuous))
            }
        }
        .foregroundColor(c.text)
        .opacity(configuration.isPressed ? 0.75 : (isEnabled ? 1 : 0.45))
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
    @ScaledMetric(relativeTo: .title3) private var size: CGFloat = 19

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.system(size: size, weight: .bold)).foregroundColor(.white)
            Spacer()
            if let count {
                Text("\(count)").font(.footnote.weight(.medium)).foregroundColor(.crowDim)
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

/// Hero stand-in when the manifest has none: a blurred first screenshot, else a designed navy backdrop
/// (blue glow, faint icon tint, diagonal hairlines, vignette). Blurring a dark icon alone gives grey mush.
struct CrowHeroBackdrop: View {
    let app: CrowAppEntry

    var body: some View {
        ZStack {
            Color.crowBG
            if let shot = app.screenshots?.first {
                AsyncImage(url: shot) { image in
                    image.resizable().scaledToFill()
                        .blur(radius: 24, opaque: true)
                        .saturation(1.2)
                        .opacity(0.7)
                } placeholder: { Color.clear }
            } else {
                RadialGradient(colors: [Color.crowBlue.opacity(0.35), .clear], center: UnitPoint(x: 0.15, y: 0.1),
                               startRadius: 0, endRadius: 320)
                if let icon = app.icon {
                    AsyncImage(url: icon) { image in
                        image.resizable().scaledToFill()
                            .blur(radius: 50, opaque: true)
                            .saturation(1.8)
                            .opacity(0.35)
                            .blendMode(.screen)
                    } placeholder: { Color.clear }
                }
                Canvas { context, size in
                    var path = Path()
                    var x = -size.height
                    while x < size.width {
                        path.move(to: CGPoint(x: x, y: size.height))
                        path.addLine(to: CGPoint(x: x + size.height, y: 0))
                        x += 14
                    }
                    context.stroke(path, with: .color(.white.opacity(0.03)), lineWidth: 1)
                }
                RadialGradient(colors: [.clear, .black.opacity(0.35)], center: .center, startRadius: 80, endRadius: 360)
            }
        }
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
    /// Card surface: 14pt continuous corners, 1pt edge, soft drop shadow, 16pt padding.
    func crowCard(padding: CGFloat = 16) -> some View {
        self
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: crowCardRadius, style: .continuous).fill(Color.crowCard)
                .shadow(color: .black.opacity(0.25), radius: 8, y: 4))
            .overlay(RoundedRectangle(cornerRadius: crowCardRadius, style: .continuous).strokeBorder(Color.crowCardEdge, lineWidth: 1))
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
