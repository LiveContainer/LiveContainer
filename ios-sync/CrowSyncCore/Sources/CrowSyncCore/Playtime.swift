import Foundation

// Crow playtime (written by the guest heartbeat in LiveContainer/LCBootstrap.m, folded by CrowStore.foldPlaytime).

/// Longest single active period counted; longer records are clamped to it.
public let playtimeMaxSession: Double = 24 * 3600
/// A record not marked ended and beaten this recently may still be running (heartbeat is every 60s).
public let playtimeLiveWindow: Double = 150

/// Library label: "Not played yet", "<1m", "48m", "12h 40m", "2h", "126h".
public func playtimeText(seconds: Double) -> String {
    guard seconds.isFinite, seconds > 0 else { return "Not played yet" }
    if seconds < 60 { return "<1m" }
    let minutes = Int(min(seconds, 1e12) / 60) // cap so Int() can't trap on absurd values
    let hours = minutes / 60
    if hours == 0 { return "\(minutes)m" }
    if hours >= 100 { return "\(hours)h" }
    let rest = minutes % 60
    return rest == 0 ? "\(hours)h" : "\(hours)h \(rest)m"
}

/// Seconds played in one session record, at most playtimeMaxSession; 0 for non-finite or reversed records.
public func foldSession(start: Double, lastBeat: Double) -> Double {
    guard start.isFinite, lastBeat.isFinite, lastBeat >= start else { return 0 }
    return min(lastBeat - start, playtimeMaxSession)
}

/// True while the guest may still be writing this record, so Crow must not fold it yet.
public func isSessionLive(lastBeat: Double, ended: Bool, now: Double) -> Bool {
    !ended && lastBeat.isFinite && abs(now - lastBeat) < playtimeLiveWindow
}
