import Foundation
import UIKit

struct LCAppGridLayout {
    // Give the app artwork more room without altering the images themselves.
    static let horizontalInset: CGFloat = 10
    static let captionAndSpacing: CGFloat = 48
    let columns: Int
    let iconSide: CGFloat
    var rowHeight: CGFloat { iconSide + Self.captionAndSpacing }

    init(columns: Int, width: CGFloat, isPad: Bool) {
        let available = max(1, width - 2 * Self.horizontalInset)
        self.columns = max(1, min(columns, Int(available / 48)))
        let cellWidth = available / CGFloat(self.columns)
        iconSide = floor(min(isPad ? 84 : 76, cellWidth * 0.88))
    }

    enum LCTitaniumPalette {
        static let graphite = UIColor(red: 20.0 / 255, green: 21.0 / 255, blue: 24.0 / 255, alpha: 1)
        static let titanium = UIColor(red: 34.0 / 255, green: 36.0 / 255, blue: 41.0 / 255, alpha: 1)
        static let metallic = UIColor(red: 54.0 / 255, green: 56.0 / 255, blue: 62.0 / 255, alpha: 1)
        static let highlight = UIColor(red: 205.0 / 255, green: 209.0 / 255, blue: 217.0 / 255, alpha: 1)
        static let secondaryText = UIColor(red: 171.0 / 255, green: 175.0 / 255, blue: 184.0 / 255, alpha: 1)
    }
}
