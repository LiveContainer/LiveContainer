import Foundation

struct LCAppGridLayout {
    static let horizontalInset: CGFloat = 16
    static let captionAndSpacing: CGFloat = 36
    let columns: Int
    let iconSide: CGFloat
    var rowHeight: CGFloat { iconSide + Self.captionAndSpacing }

    init(columns: Int, width: CGFloat, isPad: Bool) {
        let available = max(1, width - 2 * Self.horizontalInset)
        self.columns = max(1, min(columns, Int(available / 48)))
        let cellWidth = available / CGFloat(self.columns)
        iconSide = floor(min(isPad ? 76 : 66, cellWidth * 0.8))
    }
}
