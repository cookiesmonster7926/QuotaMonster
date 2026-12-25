import Foundation

/// 一拍裡讀了哪些 transcript、哪些事實要留到下一拍。
///
/// ### 為什麼不讓呼叫端直接拿 `TranscriptWatcher`
/// 一拍有兩個讀者：建 agent 樹（只讀得到有 `<sessionId>/` 兄弟目錄的），
/// 以及完成偵測（其餘的由它補讀）。清理排在補讀**之前**的話，檔案讀得到時，每個答案仍然是對的，
/// 但只有完成偵測讀的那些每拍都被清掉、每拍整份重讀（issue #27）〔讀碼〕——
/// 只在效能上看得出來的錯，改壞的當下不會有人發現。
///
/// 所以這裡不開放 `keep(only:)`：補讀與清理是同一個呼叫（`closeTick`），
/// 要留的名單由這個型別自己記，呼叫端排不出那個順序。
///
/// 用法是一拍裡任意多次 `read`，最後**恰好一次** `closeTick`。
public struct TranscriptLedger: Sendable {
    private var watcher = TranscriptWatcher()
    /// 上一次 `closeTick` 之後讀過的那些。
    private var readThisTick: Set<URL> = []
    /// 最近一次 `closeTick` 自己補讀的那些（`read` 沒讀到的）。
    /// 給 `--bench-refresh --with-completions` 報「第一拍另外補讀幾份」用。
    public private(set) var backfilled: [URL] = []

    public init() {}

    /// 現在記著幾份檔案。只給測試用。
    public var watchedCount: Int { watcher.watchedCount }
    /// 這輩子總共解析過幾行。只給測試用，理由見 `LineWatcher.linesIngested`。
    public var linesIngested: Int { watcher.linesIngested }

    /// 讀掉 `url` 新增的部分，回傳到目前為止的事實（`LineWatcher.update`）。
    public mutating func read(_ url: URL) -> TranscriptFacts {
        readThisTick.insert(url)
        return watcher.update(url)
    }

    /// `url` 這份 transcript 最後一則回覆的標記（`LineWatcher.headline`）。
    public func headline(of url: URL) -> TurnHeadline? { watcher.headline(of: url) }

    /// 結束這一拍：補讀呼叫端要看（回合起點、回覆標記）、但這一拍還沒讀過的那些，
    /// 回答各自的回合起點，然後放掉這一拍沒有人讀的 —— session 死了之後它的事實沒有人會再問，
    /// 而一份 16.1MB transcript 的 `toolUseIds` 不是可以忽略的記憶體。
    ///
    /// ⚠️ 沒有要補讀的呼叫端也要呼叫它（傳空的），否則永遠不清。
    ///
    /// - Parameter paths: sessionId → transcript。
    /// - Returns: sessionId → 回合起點。沒有那一格 ＝ 那份 transcript 從沒讀到過
    ///   （整個沒看到），不是「沒有真人訊息」。
    public mutating func closeTick(completion paths: [String: URL]) -> [String: TurnOpener.Answer] {
        var openings: [String: TurnOpener.Answer] = [:]
        backfilled = []
        for (id, url) in paths {
            // 同一拍多一次 open 是白花的。
            if !readThisTick.contains(url) {
                _ = read(url)
                backfilled.append(url)
            }
            openings[id] = watcher.opening(of: url)
        }
        watcher.keep(only: readThisTick)
        readThisTick = []
        return openings
    }
}
