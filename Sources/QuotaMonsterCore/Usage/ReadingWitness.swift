import Foundation

/// 親眼看到某個 session 的額度數字變了 —— 拿它當那組數字的年紀證據。
///
/// ### 為什麼需要它
/// `numbersAnchoredAt` 只跟著主線請求走。主線派工、停著等 subagent 時，回應一直來、
/// 額度一直漲，錨點不動〔審查實測，約 13 分鐘的真實快取：7 天百分比變了而錨點沒動 3 次，
/// 錨點年紀 447、748、1269 秒〕。只靠錨點的話，等超過 60 分鐘就會把正在變的數字標成
/// 過期：門檻通知停發、歷史停寫。
///
/// ### 為什麼「變了」可以當證據
/// payload 的額度只會因為 API 回應而改變〔讀碼 Claude Code 2.1.331〕：`rate_limits`
/// 是從行程記憶體重發的，那份記憶體只從回應標頭更新。
///
/// ### 記的是下界
/// 看到變了的那一拍，`witnessedAt` 是**上一拍**那份檔的寫入時間。回應發生在兩份檔
/// 之間，取早的那端只會偏舊、不會偏新：50 分鐘後、或 app 停了 2 小時後才看到的
/// 變化，不可以被當成剛量到的。代價：檔案每 60 秒重寫一次時，年紀最多多算約 60 秒。
///
/// ### 不算變化的
///   - 第一次看到這個 session。
///   - 窗口從有變沒有、從沒有變有 —— 那可能只是過期被濾掉。
///   - 只有 `resets_at` 變。
///   - 錨點跟上一拍不一樣。同一段對話開了兩份時，兩個行程輪流寫同一個 session id，
///     「上一份檔」是另一個行程的，不是這次回應的下界。單一行程時錨點前進本身就是
///     比上一拍更新的年紀，不記見證沒有損失。
///   - 錨點倒退、或從有變沒有：除了不算，還**清掉**這個 session 原有的見證，
///     免得另一個行程的舊數字繼承它。
///
/// ### 已知限制
///   - 兩個行程都沒有錨點時，輪流寫同一個 session id 擋不住，每換一次都算變化。
///   - `expires_at` 合法變成 null 時也會清掉見證（偏舊，不偏新）。
///   - 見證要靠檔案持續重寫，那來自使用者自己設的 `statusLine.refreshInterval`。
///     沒設的人，主線等待期間檔案可能不重寫〔文件說〕，這個型別幫不到。
///   - 百分比超過 60 分鐘沒跳 1% 仍會過期〔推論，未實測〕。
///   - 只活在記憶體裡。app 重開後沒有任何見證，退回只用錨點。
public struct ReadingWitness: Sendable {

    private struct Seen: Sendable {
        var fiveHourPercent: Int?
        var sevenDayPercent: Int?
        var capturedAt: Date
        var anchor: Date?
        var witnessedAt: Date?
    }

    /// sessionId → 上一拍的讀數。
    private var seen: [String: Seen] = [:]

    public init() {}

    /// 一拍呼叫一次，給這一拍讀到的**全部** payload：沒出現在裡面的 session
    /// 紀錄就放掉（記憶體不可以無限長），之後再出現當第一次看到。
    ///
    /// - Returns: sessionId → 最後一次看到它的數字變了時，上一拍那份的檔案時間（下界）。
    ///   沒看過它變的 session 不在裡面。
    public mutating func observe(_ payloads: [StatusLinePayload]) -> [String: Date] {
        var next: [String: Seen] = [:]
        // 同一個 id 出現兩次時取檔案時間新的（與 `DataStore` 的取法相同）。
        for p in payloads.sorted(by: { $0.capturedAt < $1.capturedAt }) {
            guard let id = p.sessionId else { continue }
            let before = seen[id]
            var now = Seen(fiveHourPercent: p.fiveHour?.percent,
                           sevenDayPercent: p.sevenDay?.percent,
                           capturedAt: p.capturedAt,
                           anchor: p.numbersAnchoredAt,
                           witnessedAt: before?.witnessedAt)
            if let before {
                if Self.wentBack(from: before.anchor, to: now.anchor) {
                    now.witnessedAt = nil
                } else if now.anchor == before.anchor,
                          Self.changed(before.fiveHourPercent, now.fiveHourPercent)
                            || Self.changed(before.sevenDayPercent, now.sevenDayPercent) {
                    now.witnessedAt = before.capturedAt
                }
            }
            next[id] = now
        }
        seen = next
        return next.compactMapValues(\.witnessedAt)
    }

    /// 上一拍有錨點，這一拍比它早、或整個沒有。
    private static func wentBack(from before: Date?, to after: Date?) -> Bool {
        guard let before else { return false }
        guard let after else { return true }
        return after < before
    }

    /// 前後兩拍都有值、而值不同。任一邊沒有都不算。
    private static func changed(_ before: Int?, _ after: Int?) -> Bool {
        guard let before, let after else { return false }
        return before != after
    }
}
