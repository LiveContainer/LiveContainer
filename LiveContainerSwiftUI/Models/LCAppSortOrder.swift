import Foundation

enum LCAppSortOrder: String, CaseIterable {
    case installationDate
    case lastLaunched
    case alphabetical
    case reverseAlphabetical

    var title: String { "lc.appList.sort.\(rawValue)".loc }

    func date(for app: LCAppModel) -> Date? {
        switch self {
        case .installationDate: return app.appInfo.installationDate
        case .lastLaunched: return app.appInfo.lastLaunched
        case .alphabetical, .reverseAlphabetical: return nil
        }
    }

    func precedes(_ lhs: LCAppModel, _ rhs: LCAppModel) -> Bool {
        let lhsDate = date(for: lhs) ?? .distantPast
        let rhsDate = date(for: rhs) ?? .distantPast
        if lhsDate != rhsDate {
            return lhsDate > rhsDate
        }
        let nameOrder = lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName)
        if nameOrder == .orderedSame {
            return (lhs.appInfo.bundlePath() ?? "") < (rhs.appInfo.bundlePath() ?? "")
        }
        return nameOrder == (self == .reverseAlphabetical ? .orderedDescending : .orderedAscending)
    }
}
