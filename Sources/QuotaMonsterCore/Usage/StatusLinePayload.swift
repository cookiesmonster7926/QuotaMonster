import Foundation

/// Claude Code 餵給 statusLine 指令的那一份 JSON，解析後的樣子。
///
/// 這份 payload 是跟著回應走的額度來源（另一個是 `/usage` 報表）。`~/.claude.json` 的 `cachedUsageUtilization`
/// 實測可以整整 16 小時不更新，而且過期的窗口還留在裡面；statusLine 的 `rate_limits`
/// 則是跟著 API 回應走，而且 Claude Code 會把已重置的窗口直接拿掉
/// （二進位 `MSn` 過濾），所以它只會是「活的，或沒有」。
///
/// 也是唯一拿得到 `context_window`（每個 session 的 context 壓力）的地方。
///
/// ⚠️ **payload 裡沒有任何帳號識別。** `accountUuid` 那條防線在這個來源不存在
/// （二進位裡 `accountEpoch` 有被追蹤，但從不序列化）。不要假裝擋得住換帳號。
public struct StatusLinePayload: Equatable, Sendable {

    /// 一定會有，除非未來版本改了鍵名。認不出來時仍然收下這筆 ——
    /// 額度是帳號層級的資料，本來就與 session 無關。
    public let sessionId: String?

    /// 擷取時間 = **檔案 mtime**。payload 本身沒有「什麼時候產生的」時間戳。
    ///
    /// ⚠️ 這是「檔案什麼時候寫的」，不是「`rate_limits` 那組數字什麼時候量的」。
    /// 閒置的 session 也一直重寫快取，數字卻是舊的。數字的年紀看 `numbersAnchoredAt`。
    public let capturedAt: Date

    /// `rate_limits` 那組數字最後一次由 API 回應更新時間的**代理**：
    /// `prompt_cache.expires_at − prompt_cache.ttl`。比 `capturedAt` 晚超過 1 秒的不收，
    /// 1 秒以內（整秒進位的誤差）夾到 `capturedAt`。
    ///
    /// ⚠️ nil 是「不知道」。沒有 `prompt_cache` 的不只是沒對話過的 session
    /// 〔實測 2026-12-26：81 份快取 48 份沒有〕：〔審查實測〕18 份持續重寫的快取裡，
    /// 8 份講過話（`total_api_duration_ms` > 0）卻沒有 `prompt_cache`，成因沒查。
    /// 什麼情況下可以拿 `capturedAt` 代替只有一個定義點：`UsageSourceSelector`
    /// 的「有效時間」。
    ///
    /// ### 它是代理，不是保證的下界
    ///   - 〔讀碼 Claude Code 2.1.331〕主線請求在同一個函式裡記提示快取、
    ///     並從回應標頭更新額度，所以兩者是同一次回應。
    ///   - subagent 的回應會更新額度但不動錨點：錨點會把年紀估得偏舊，不會偏新。
    ///   - 另有一條 cache keep-alive 的路只續快取、不更新額度（量測機上的開關是關的，
    ///     2.1.348 之後的版本找不到相關字串）。開著的話錨點會偏新。
    public let numbersAnchoredAt: Date?

    /// 原始 JSON 有 `five_hour` 這個窗口，但讀不成一個還活著的讀數，所以 `fiveHour` 是 nil。
    /// 最常見的原因是 `resets_at` 已經過了；格式壞掉的也算在這裡。
    ///
    /// ⚠️ 用來分開兩件事：「這份 payload 提過 5 小時窗口」與「完全沒有」。
    /// ⚠️ 只看得到檔案裡寫了什麼。〔讀碼 2.1.331〕Claude Code 自己也會把過期的窗口
    /// 從 payload 拿掉，重置**之後**才渲染的檔案連這個鍵都沒有，這裡是 false。
    public let fiveHourDropped: Bool

    public let modelDisplayName: String?
    public let cwd: String?

    /// 0–100 的整數，可能為 nil（session 還沒發出第一個 API 呼叫，
    /// 或剛 `/compact` 完）。nil 與 0% 是兩回事。
    public let contextUsedPercent: Int?
    /// 200000，或延伸脈絡模型的 1000000。
    public let contextWindowSize: Int?
    /// `input + cache_creation + cache_read`，要比整數百分比更細的解析度時用這個。
    public let totalInputTokens: Int?

    public let fiveHour: UsageWindow?
    public let sevenDay: UsageWindow?
    /// 只有走 Claude gateway 的帳號才會有。百分比可以超過 100。
    public let spendLimit: UsageWindow?

    /// `numbersAnchoredAt` 與 `fiveHourDropped` 刻意不給預設值：漏接線要是編譯錯誤。
    public init(sessionId: String?, capturedAt: Date,
                numbersAnchoredAt: Date?, fiveHourDropped: Bool,
                modelDisplayName: String? = nil, cwd: String? = nil,
                contextUsedPercent: Int? = nil, contextWindowSize: Int? = nil,
                totalInputTokens: Int? = nil,
                fiveHour: UsageWindow? = nil, sevenDay: UsageWindow? = nil,
                spendLimit: UsageWindow? = nil) {
        self.sessionId = sessionId
        self.capturedAt = capturedAt
        self.numbersAnchoredAt = numbersAnchoredAt
        self.fiveHourDropped = fiveHourDropped
        self.modelDisplayName = modelDisplayName
        self.cwd = cwd
        self.contextUsedPercent = contextUsedPercent
        self.contextWindowSize = contextWindowSize
        self.totalInputTokens = totalInputTokens
        self.fiveHour = fiveHour
        self.sevenDay = sevenDay
        self.spendLimit = spendLimit
    }

    /// 這筆 payload 能不能當成**額度來源**。
    ///
    /// ⚠️ 刻意**不算** `spendLimit`。`UsageSnapshot` 只帶 five_hour 與 seven_day，
    /// 所以一筆只有 spend_limit 的 payload 就算勝出，換算出來的快照三個數字全是「—」——
    /// 那比顯示一個 16 小時前的舊數字更糟。`spendLimit` 仍然解析並保留在這個型別上，
    /// 只是還沒有人消費它。
    public var hasAnyWindow: Bool {
        fiveHour != nil || sevenDay != nil
    }

    /// 原始 JSON 提過 `five_hour`（不管讀不讀得成）。false ＝ 完全沒有這個鍵。
    public var mentionsFiveHour: Bool {
        fiveHour != nil || fiveHourDropped
    }
}
