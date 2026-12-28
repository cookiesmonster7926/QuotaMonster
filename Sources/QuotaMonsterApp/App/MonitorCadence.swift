import Foundation

/// `UsageLedgerMonitor` 與 `BoardMonitor` 共用的節奏：同時只有一輪、有人看與沒人看各一種間隔、
/// 打開的那一刻要一次。時間一律由呼叫端傳入。
struct MonitorCadence {

    /// 計時器的拍子不準，早這麼一點也算到期；不然 5 秒一次會變成 10 秒一次。
    static let slack: TimeInterval = 0.5

    let watchedEvery: TimeInterval
    let idleEvery: TimeInterval
    /// 打開時離上一輪開始不到這麼久就不重跑。
    let openGap: TimeInterval

    private(set) var watched = false
    private(set) var running = false
    /// 這一輪進行中有人要新的。
    private var again = false
    private var startedAt: Date?

    /// 要自己寫：較舊的編譯器看到 private 的欄位，自動產生的 init 也會變成 private。
    init(watchedEvery: TimeInterval, idleEvery: TimeInterval, openGap: TimeInterval) {
        self.watchedEvery = watchedEvery
        self.idleEvery = idleEvery
        self.openGap = openGap
    }

    /// 這一拍該不該開一輪。間隔從上一輪**開始**算，錯過的拍子不累積 —— 睡眠醒來只有一輪。
    func isDue(now: Date) -> Bool {
        guard !running else { return false }
        guard let startedAt else { return true }
        let elapsed = now.timeIntervalSince(startedAt)
        // 負的＝時鐘被往回撥，不擋。
        return elapsed < 0 || elapsed >= (watched ? watchedEvery : idleEvery) - Self.slack
    }

    mutating func started(at time: Date) {
        running = true
        again = false
        startedAt = time
    }

    /// 佔住這一輪的位置、但不是一次掃描（只用帳本重做結果）：起點不動，下一次掃描不往後延。
    mutating func borrowed() {
        running = true
    }

    /// 回傳：要不要馬上補跑一次。
    mutating func finished() -> Bool {
        running = false
        defer { again = false }
        return again
    }

    /// 回傳 true ＝ 現在就開一輪。
    mutating func setWatched(_ value: Bool, now: Date) -> Bool {
        let opened = value && !watched
        watched = value
        guard opened else { return false }
        if let startedAt, case 0..<openGap = now.timeIntervalSince(startedAt) { return false }
        if running {
            again = true
            return false
        }
        return true
    }

    /// 停掉時叫：下一次開始的第一拍就跑。進行中的那一輪仍然算在跑。
    mutating func forget() {
        startedAt = nil
        again = false
    }
}
