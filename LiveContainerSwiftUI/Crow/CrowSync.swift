import Foundation
import CrowSyncCore

/// Save sync (docs/SYNC.md); full integration follows.
enum CrowSyncLink {
    static let backoff = Backoff.delay(attempt: 0)
}
