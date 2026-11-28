import SwiftUI
import UIKit

extension UIColor {
    convenience init(crowHex hex: UInt32, alpha: CGFloat = 1) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255,
                  green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255,
                  alpha: alpha)
    }

    // Midnight Plumage tokens (board r15). UIKit and appearance proxies use these; Color twins below.
    static let crowBG = UIColor(crowHex: 0x0E1220)
    static let crowCard = UIColor(crowHex: 0x1D2438)
    static let crowSurface2 = UIColor(crowHex: 0x1A2033)
    static let crowCardEdge = UIColor(crowHex: 0x343D58)
    static let crowTextPrimary = UIColor(crowHex: 0xF2F4F8)
    static let crowTextSecondary = UIColor(crowHex: 0xA9B0C5)
    static let crowText = UIColor(crowHex: 0xC7CBD6)
    static let crowDim = UIColor(crowHex: 0x8891AA)
    static let crowMonoText = UIColor(crowHex: 0xE8E9EE)
    static let crowLavender = UIColor(crowHex: 0x8F9BD8)
    static let crowViolet = UIColor(crowHex: 0x8B5CF6)
    static let crowTeal = UIColor(crowHex: 0x22D3EE)
    static let crowTealText = UIColor(crowHex: 0x67E8F9)
    static let crowGreen = UIColor(crowHex: 0x2FD158)
    static let crowWarning = UIColor(crowHex: 0xFFB454)
    /// Selected tab in the system tab bar.
    static let crowTabTint = UIColor(crowHex: 0xF4F5F7)
}

extension Color {
    init(crowHex hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }

    /// Page base; CrowBackground adds the violet glow. crowBGBottom kept for old call sites (flat now).
    static let crowBG = Color(uiColor: .crowBG)
    static let crowBGBottom = Color(uiColor: .crowBG)
    /// Cards, tab bar, outline buttons.
    static let crowCard = Color(uiColor: .crowCard)
    static let crowCardEdge = Color(uiColor: .crowCardEdge)
    /// Sync card, link rows, round header buttons.
    static let crowSurface2 = Color(uiColor: .crowSurface2)
    /// Download bar and other docked surfaces.
    static let crowPanel = Color(uiColor: .crowSurface2)
    /// Empty part of progress tracks; also the well behind the manifest URL field.
    static let crowTrack = Color(uiColor: .crowBG)
    /// Old accent name, now teal: progress, status dots, links.
    static let crowBlue = Color(uiColor: .crowTeal)
    static let crowTeal = Color(uiColor: .crowTeal)
    /// Teal text on a teal tint (Install, CURRENT chip).
    static let crowTealText = Color(uiColor: .crowTealText)
    /// Done, toggles, hero card edge and glow.
    static let crowViolet = Color(uiColor: .crowViolet)
    /// Section eyebrows.
    static let crowLavender = Color(uiColor: .crowLavender)
    static let crowTextPrimary = Color(uiColor: .crowTextPrimary)
    static let crowTextSecondary = Color(uiColor: .crowTextSecondary)
    static let crowText = Color(uiColor: .crowText)
    static let crowDim = Color(uiColor: .crowDim)
    /// Mono values (stats, version numbers).
    static let crowMonoText = Color(uiColor: .crowMonoText)
    static let crowGreen = Color(uiColor: .crowGreen)
    static let crowGreenDark = Color(uiColor: .crowGreen)
    /// Green text on an 18% green fill (pills).
    static let crowGreenText = Color(crowHex: 0x5AD283)
    /// Text on the Play button.
    static let crowPlayText = Color(crowHex: 0x04140A)
    static let crowWarning = Color(uiColor: .crowWarning)
    /// Hairlines inside cards and between stats.
    static let crowLine = Color.white.opacity(0.08)
}

extension Font {
    /// Space Grotesk (titles); falls back to SF Rounded when the font is not registered.
    static func crowDisplay(_ size: CGFloat, weight: Font.Weight = .bold, relativeTo style: Font.TextStyle = .title) -> Font {
        crowFont(family: "SpaceGrotesk", size: size, weight: weight, style: style, fallback: .rounded)
    }

    /// Inter (body text); falls back to SF.
    static func crowBody(_ size: CGFloat, weight: Font.Weight = .regular, relativeTo style: Font.TextStyle = .body) -> Font {
        crowFont(family: "Inter", size: size, weight: weight, style: style, fallback: .default)
    }

    /// JetBrains Mono (versions, sizes, URLs); falls back to SF Mono.
    static func crowMono(_ size: CGFloat, weight: Font.Weight = .regular, relativeTo style: Font.TextStyle = .footnote) -> Font {
        crowFont(family: "JetBrainsMono", size: size, weight: weight, style: style, fallback: .monospaced)
    }

    private static func crowFont(family: String, size: CGFloat, weight: Font.Weight, style: Font.TextStyle,
                                 fallback: Font.Design) -> Font {
        let name = "\(family)-\(CrowFonts.suffix(for: weight))"
        if CrowFonts.available.contains(name) {
            return .custom(name, size: size, relativeTo: style)
        }
        return .system(size: UIFontMetrics(forTextStyle: style.crowUIKit).scaledValue(for: size), weight: weight, design: fallback)
    }
}

private extension Font.TextStyle {
    var crowUIKit: UIFont.TextStyle {
        switch self {
        case .largeTitle: return .largeTitle
        case .title: return .title1
        case .title2: return .title2
        case .title3: return .title3
        case .headline: return .headline
        case .subheadline: return .subheadline
        case .callout: return .callout
        case .footnote: return .footnote
        case .caption: return .caption1
        case .caption2: return .caption2
        default: return .body
        }
    }
}

/// Cards.
let crowCardRadius: CGFloat = 16
/// Hero card (installed app on Library).
let crowHeroRadius: CGFloat = 20
/// Buttons, inputs, thumbnails and screenshots.
let crowRadius: CGFloat = 14

/// Flat Crow button. Full size is 52pt tall (`.play`) or 44pt; `compact` is the small row button (36pt, 44pt tap target).
/// `.tinted` and `.plain` are the old names and render as `.install` and `.outline`.
struct CrowButton: ButtonStyle {
    enum Kind { case play, install, outline, ghost, tinted, plain }
    var kind: Kind
    var compact = false
    @Environment(\.isEnabled) private var isEnabled

    private var style: (fill: Color, stroke: Color, text: Color) {
        switch kind {
        // Dark text on #2FD158 is ~9:1; this deliberately reverses DESIGN_PASS #13 (white on darker green), don't "fix" it.
        case .play: return (.crowGreen, .clear, .crowPlayText)
        case .install, .tinted: return (Color.crowTeal.opacity(0.18), Color.crowTeal.opacity(0.55), .crowTealText)
        case .outline, .plain: return (.crowCard, .crowCardEdge, .crowText)
        case .ghost: return (Color.white.opacity(0.01), Color.white.opacity(0.14), .crowText)
        }
    }

    private var radius: CGFloat {
        switch kind {
        case .install, .tinted: return compact ? 18 : crowRadius
        case .ghost: return 12
        default: return crowRadius
        }
    }

    func makeBody(configuration: Configuration) -> some View {
        let s = style
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return Group {
            if compact {
                configuration.label
                    .font(.crowBody(13, weight: .semibold, relativeTo: .subheadline))
                    .lineLimit(1)
                    .padding(.horizontal, 16)
                    .frame(minWidth: 76, minHeight: 36)
                    .background(shape.fill(s.fill))
                    .overlay(shape.strokeBorder(s.stroke, lineWidth: 1))
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            } else {
                configuration.label
                    .font(kind == .ghost ? .crowBody(13, weight: .semibold, relativeTo: .subheadline)
                                         : .crowBody(kind == .play ? 17 : 14, weight: .semibold, relativeTo: .headline))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, minHeight: kind == .play ? 52 : 44)
                    .background(shape.fill(s.fill))
                    .overlay(shape.strokeBorder(s.stroke, lineWidth: 1))
            }
        }
        .foregroundColor(s.text)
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

/// Lavender uppercase section label ("INSTALLED", "MANIFEST URL").
struct CrowEyebrow: View {
    let title: String
    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title.uppercased())
            .font(.crowBody(13, weight: .semibold, relativeTo: .footnote))
            .tracking(1.04)
            .foregroundColor(.crowLavender)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Eyebrow with an optional count on the right ("UPDATES ... 1").
struct CrowSectionHeader: View {
    let title: String
    var count: Int? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            CrowEyebrow(title)
            Spacer()
            if let count {
                Text("\(count)").font(.crowMono(13, relativeTo: .footnote)).foregroundColor(.crowDim)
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
                    Color.crowTeal.opacity(0.35)
                    LinearGradient(colors: [Color.crowTeal.opacity(0.35), .crowTealText, Color.crowTeal.opacity(0.35)],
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
/// (violet glow, faint icon tint, diagonal hairlines, vignette). Blurring a dark icon alone gives grey mush.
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
                RadialGradient(colors: [Color.crowViolet.opacity(0.3), .clear], center: UnitPoint(x: 0.15, y: 0.1),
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
            LinearGradient(colors: [Color(crowHex: 0x2A3852), .crowCard], startPoint: .top, endPoint: .bottom)
                .overlay(Text(name.prefix(1).uppercased())
                    .font(.system(size: size * 0.42, weight: .bold, design: .rounded))
                    .foregroundColor(.crowDim))
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
        .accessibilityHidden(true)
    }
}

/// Ink page background with a faint violet glow from the top-left corner (keep it subtle).
struct CrowBackground: View {
    var body: some View {
        ZStack {
            Color.crowBG
            RadialGradient(gradient: Gradient(stops: [
                .init(color: Color.crowViolet.opacity(0.12), location: 0),
                .init(color: Color.crowViolet.opacity(0.07), location: 0.5),
                .init(color: Color.crowViolet.opacity(0), location: 1),
            ]), center: .topLeading, startRadius: 0, endRadius: 440)
        }
        .ignoresSafeArea()
    }
}

extension View {
    /// Card surface: 16pt continuous corners, 1pt edge, soft drop shadow, 16pt padding.
    /// `hero` is the Library installed card: 20pt corners, violet 25% edge, faint violet wash, deeper shadow.
    func crowCard(padding: CGFloat = 16, hero: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: hero ? crowHeroRadius : crowCardRadius, style: .continuous)
        return self
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(Color.crowCard)
                .overlay(hero ? shape.fill(LinearGradient(colors: [Color.crowViolet.opacity(0.12), Color.crowViolet.opacity(0)],
                                                          startPoint: .topLeading, endPoint: .bottomTrailing)) : nil)
                .shadow(color: .black.opacity(hero ? 0.53 : 0.3), radius: hero ? 12 : 8, y: hero ? 8 : 4))
            .overlay(shape.strokeBorder(hero ? Color.crowViolet.opacity(0.25) : Color.white.opacity(0.06), lineWidth: 1))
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
