import Foundation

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
}
