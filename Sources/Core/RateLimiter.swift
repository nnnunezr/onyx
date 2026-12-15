import Foundation

/// Rolling-window request budget. Not thread safe: call from one queue (the main thread).
struct RateLimiter {
    let limit: Int
    let window: TimeInterval
    private var stamps: [Date] = []

    init(limit: Int, window: TimeInterval) {
        self.limit = limit
        self.window = window
    }

    /// True and records the request when under the limit; false when the window is full.
    mutating func allow(now: Date = Date()) -> Bool {
        stamps.removeAll { now.timeIntervalSince($0) >= window }
        guard stamps.count < limit else { return false }
        stamps.append(now)
        return true
    }
}
