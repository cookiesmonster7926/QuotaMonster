import Foundation

/// 什麼時候掃 Rex。只管排程，執行在 App 層的 `RexMonitor`。
public struct RexSchedule: Sendable {
    /// 一拍多久。
    public static let interval: TimeInterval = 3
    /// 找不到 `rex` 之後，多久才再找一次。
    public static let searchInterval: TimeInterval = 60

    public enum Step: Equatable, Sendable {
        /// 上一拍還沒回來，這一拍跳過。
        case busy
        /// 沒裝 Rex。
        case disabled
        /// 用這個執行檔掃一次。回來之後要呼叫 `finished()`。
        case scan(URL)
    }

    private var inFlight = false
    private var lastMissingAt: Date?

    public init() {}

    public mutating func next(now: Date, find: () -> URL?) -> Step {
        if inFlight { return .busy }
        if let at = lastMissingAt, now.timeIntervalSince(at) < Self.searchInterval { return .disabled }
        guard let exe = find() else {
            lastMissingAt = now
            return .disabled
        }
        lastMissingAt = nil
        inFlight = true
        return .scan(exe)
    }

    public mutating func finished() { inFlight = false }
}
