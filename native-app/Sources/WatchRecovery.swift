import Foundation

/// One instance per floating video, retained across watch-page navigations.
/// A progressing ad resets the stall timer but never proves that content
/// playback recovered, nor does it replenish the retry budget.
struct WatchRecovery {
    private(set) var playedContent = false
    private(set) var retries = 0
    private(set) var status = "loading"
    private(set) var lastProgress: TimeInterval = 0
    private var phaseStarted: TimeInterval = 0
    private var stableSince: TimeInterval?
    private var sawMedia = false

    mutating func navigated(at now: TimeInterval, retry: Bool = false) {
        if retry { retries += 1 }
        status = "loading"
        sawMedia = false
        restartTimer(at: now)
    }

    mutating func restartTimer(at now: TimeInterval) {
        lastProgress = now
        phaseStarted = now
        stableSince = nil
    }

    mutating func observe(_ state: [String: Any]?, at now: TimeInterval, wantsPlay: Bool) {
        let next = state?["status"] as? String ?? (sawMedia ? "missing-source" : "loading")
        if next != status {
            phaseStarted = now
            status = next
        }
        if state?["ready"] as? Bool == true { sawMedia = true }
        if !wantsPlay || status == "ended" {
            restartTimer(at: now)
            return
        }
        if state?["progressing"] as? Bool == true { lastProgress = now }
        if state?["checkpoint"] as? Double != nil {
            playedContent = true
            if stableSince == nil { stableSince = now }
            if let start = stableSince, now - start >= 5 { retries = 0 }
        } else {
            stableSince = nil
        }
    }

    func timedOut(at now: TimeInterval) -> Bool {
        let phaseAge = now - phaseStarted
        switch status {
        case "missing-source" where sawMedia:
            // Leave a short grace period for an in-place source swap.
            if phaseAge >= 4 { return true }
        case "seeking":
            // currentTime can already equal the target while WebKit is
            // indefinitely awaiting seek completion.
            if phaseAge >= 8 { return true }
        case "resuming":
            if phaseAge >= 12 { return true }
        default:
            break
        }
        // Covers ordinary buffering, ad loading, a hung document or a page
        // cycling through several states without actually advancing.
        return now - lastProgress >= 20
    }
}
