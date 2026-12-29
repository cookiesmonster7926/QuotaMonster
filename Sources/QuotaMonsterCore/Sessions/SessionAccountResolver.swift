import Foundation

/// 每個 session 屬於哪個帳號，用設定目錄表示。哪個目錄是哪個帳號不在這裡判。
///
/// 只有本機、不是桌面 App 的 session 讀行程環境；其他一律 `unknown`。
public struct SessionAccountResolver: Sendable {

    private struct Known: Sendable {
        let processStart: Date
        let value: ProcessConfigDir
    }

    /// 只存確定的結果。鍵是 pid，`processStart` 對不上就是另一個行程。
    private var known: [Int32: Known] = [:]
    private let startTimeOf: @Sendable (Int32) -> Date?
    private let configDirOf: @Sendable (Int32) -> ProcessConfigDir

    public init(startTimeOf: @escaping @Sendable (Int32) -> Date? = ProcessLiveness.processStartTime,
                configDirOf: @escaping @Sendable (Int32) -> ProcessConfigDir
                    = { ProcessConfigDirReader().configDir(of: $0) }) {
        self.startTimeOf = startTimeOf
        self.configDirOf = configDirOf
    }

    /// - Parameter origin: 既有的來源判定（`SessionPlacement.origin`），還沒有就給 `.unknown`。
    /// - Returns: sessionId → 設定目錄。不在 `sessions` 裡的就忘掉。
    public mutating func resolve(_ sessions: [LiveSession],
                                 origin: (ClaudeSession) -> SessionOrigin) -> [String: ProcessConfigDir] {
        var out: [String: ProcessConfigDir] = [:]
        var seen: [Int32: Known] = [:]
        for live in sessions {
            let session = live.session
            // 桌面 App 用的是它自己登入的帳號，行程環境說明不了。每一拍都先擋，不看快取。
            guard session.entrypoint != SessionOrigin.desktopEntrypoint,
                  origin(session) != .desktopApp,
                  let start = startTimeOf(session.pid),
                  // 與 `ProcessLiveness.isAlive` 同一條：pid 可能已經被回收給別的行程。
                  abs(start.timeIntervalSince(session.startedAt)) < ProcessLiveness.reuseTolerance
            else {
                out[session.sessionId] = .unknown
                continue
            }

            if let cached = known[session.pid], cached.processStart == start {
                seen[session.pid] = cached
                out[session.sessionId] = cached.value
                continue
            }

            var value = configDirOf(session.pid)
            // 讀的途中換了行程：讀到的不知道是誰的。
            if startTimeOf(session.pid) != start { value = .unknown }
            if value != .unknown { seen[session.pid] = Known(processStart: start, value: value) }
            out[session.sessionId] = value
        }
        known = seen
        return out
    }

    /// 別台機器的 session 沒有本機行程可讀。
    public static func resolve(remote: RemoteSession) -> ProcessConfigDir { .unknown }
}
