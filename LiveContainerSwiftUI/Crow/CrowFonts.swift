import CoreText
import SwiftUI
import UIKit

/// Registers Crow's bundled fonts at runtime. They ship inside LiveContainerSwiftUI.framework, which
/// the app's UIAppFonts can't see, so they go through CTFontManager instead.
final class CrowFonts {
    static let families = ["SpaceGrotesk", "Inter", "JetBrainsMono"]
    /// PostScript names usable by Font.crowDisplay/crowBody/crowMono; empty means system fallbacks.
    private(set) static var available: Set<String> = []

    /// Call once, early in app init (main thread), before any view asks for a Crow font.
    static func register() {
        let bundle = Bundle(for: CrowFonts.self)
        var urls: [URL] = []
        for ext in ["ttf", "otf"] {
            // Crow/Fonts may land flat in the framework root (synchronized group) or keep its folder.
            urls += bundle.urls(forResourcesWithExtension: ext, subdirectory: "Fonts") ?? []
            urls += bundle.urls(forResourcesWithExtension: ext, subdirectory: nil) ?? []
        }
        var seen = Set<String>()
        for url in urls where seen.insert(url.lastPathComponent).inserted {
            var error: Unmanaged<CFError>?
            if !CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error) {
                let cfError = error?.takeRetainedValue()
                // Already registered is fine (e.g. a second call); anything else is worth a log line.
                if let cfError, CFErrorGetCode(cfError) == CTFontManagerError.alreadyRegistered.rawValue { continue }
                NSLog("[Crow] font register failed for \(url.lastPathComponent): \(String(describing: cfError))")
            }
        }
        // Probe the exact PostScript names crowFont asks for; static TTFs often report "Inter SemiBold" as their family.
        let weights = ["Light", "Regular", "Medium", "SemiBold", "Bold"]
        available = Set(families.flatMap { f in weights.map { "\(f)-\($0)" } }.filter { UIFont(name: $0, size: 12) != nil })
        NSLog("[Crow] fonts: \(urls.isEmpty ? "none bundled, using system" : available.sorted().joined(separator: ", "))")
    }

    /// PostScript weight suffix of the static font files ("Inter-SemiBold").
    static func suffix(for weight: Font.Weight) -> String {
        switch weight {
        case .ultraLight, .thin, .light: return "Light"
        case .medium: return "Medium"
        case .semibold: return "SemiBold"
        case .bold, .heavy, .black: return "Bold"
        default: return "Regular"
        }
    }
}
