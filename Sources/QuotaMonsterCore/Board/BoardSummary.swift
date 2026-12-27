import Foundation

public enum BoardFreshness: Equatable, Sendable {
    case fresh, stale, expired

    /// 超過這麼久沒更新就是過期。對應 mod `share.ts` 的 `STALE_MS`。
    public static let staleAfter: TimeInterval = 120
    /// 超過這麼久，看板那邊會刪檔。對應 mod `share.ts` 的 `EXPIRE_MS`。
    public static let expireAfter: TimeInterval = 86_400

    /// 時間在未來超過 `staleAfter`（時鐘不準）算 stale，跟 mod 的 `freshness` 一樣。
    public init(atMs: Double, now: Date) {
        let age = now.timeIntervalSince1970 - atMs / 1000
        if !age.isFinite || age < -Self.staleAfter { self = .stale }
        else if age <= Self.staleAfter { self = .fresh }
        else if age <= Self.expireAfter { self = .stale }
        else { self = .expired }
    }
}

/// 一個 session 給畫面用的數字。
public struct BoardSummary: Equatable, Sendable {
    public var completed: Int
    public var total: Int
    /// 進行中幾張。檔案不新鮮時是 nil：不知道那些工單後來怎樣了。
    public var running: Int?
    /// 呼叫數超過那份檔自己上限的張數；呼叫數不知道的不算。
    public var overLimit: Int
    public var freshness: BoardFreshness

    public init(_ session: BoardSession, now: Date) {
        freshness = BoardFreshness(atMs: session.atMs, now: now)
        completed = session.tickets.filter { $0.status == .completed }.count
        total = session.tickets.count
        running = freshness == .fresh
            ? session.tickets.filter { $0.status == .running }.count : nil
        overLimit = session.tickets.filter { t in
            t.calls.map { Double($0) > session.callLimit } ?? false
        }.count
    }
}
