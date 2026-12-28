import Foundation
import QuotaMonsterCore

/// 一次同步看到的派工紀錄。
struct BoardSnapshot: Equatable, Sendable {
    /// 看板現在的 session（`sync` 回傳的那一份，`atMs` 是看板的心跳）。
    /// nil ＝ 看板沒裝（資料夾列不出來），與「沒有工單」的 `[]` 不同。
    let live: [BoardSession]?
    /// app 自己保存的全部，含看板已經清掉的；`atMs` 是內容最後變動的時刻。
    let history: [BoardSession]
    /// 這一次同步開始的時刻。
    let updatedAt: Date

    /// 畫面要用的清單：同一個 session 以現況為準（新不新鮮只有它知道），最近更新的在前。
    var sessions: [BoardSession] {
        var byId: [String: BoardSession] = [:]
        for s in history { byId[s.sessionId] = s }
        for s in live ?? [] { byId[s.sessionId] = s }
        return byId.values.sorted { ($1.atMs, $0.sessionId) < ($0.atMs, $1.sessionId) }
    }
}

/// 監看器那一側的快取。一次只有一輪在用；鎖只是讓它過得了 `Sendable`。
private final class BoardCacheBox: @unchecked Sendable {
    private let lock = NSLock()
    private var cache = BoardHistoryCache()

    func read(home: URL, now: Date) -> (live: [BoardSession]?, history: [BoardSession]) {
        lock.withLock {
            let history = BoardHistory(home: home)
            let live = history.sync(now: now, cache: &cache).sessions
            return (live, history.load(cache: &cache))
        }
    }
}

/// 在背景把看板的共用檔併進 app 的紀錄：有人看 5 秒一次（打開立刻一次），沒人看 60 秒一次。
@MainActor
final class BoardMonitor {

    typealias Read = @Sendable (_ home: URL, _ now: Date)
        -> (live: [BoardSession]?, history: [BoardSession])

    /// 每同步完一次叫一次（`stop()` 不叫）。
    var onChange: ((BoardSnapshot) -> Void)?
    /// nil ＝ 還沒讀到第一次。
    private(set) var snapshot: BoardSnapshot?

    private let home: URL
    private let tick: TimeInterval
    private let now: () -> Date
    /// nil ＝ 用 `cache` 那一份讀法。
    private let read: Read?
    /// `stop()` 換一個新的：收尾中的那一輪還拿著舊的。
    private var cache = BoardCacheBox()
    private var cadence = MonitorCadence(watchedEvery: 5, idleEvery: 60, openGap: 0)
    private var timer: Timer?
    private var task: Task<Void, Never>?
    /// `stop()` 之後，先前派出去的結果不收。
    private var generation = 0

    init(home: URL,
         tick: TimeInterval = 5,
         now: @escaping () -> Date = { Date() },
         read: Read? = nil) {
        self.home = home
        self.tick = tick
        self.now = now
        self.read = read
    }

    /// 有一次同步還沒收完。
    var isRunning: Bool { cadence.running }

    func start() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: tick, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.poll() }
        }
        // .common：選單追蹤（面板開著）時也要走。
        RunLoop.main.add(t, forMode: .common)
        timer = t
        poll()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        generation += 1
        cadence.forget()
        snapshot = nil
        cache = BoardCacheBox()
    }

    /// 有沒有人在看。
    func setWatched(_ watched: Bool) {
        if cadence.setWatched(watched, now: now()), timer != nil { begin() }
    }

    /// 一拍。
    func poll() {
        guard timer != nil, cadence.isDue(now: now()) else { return }
        begin()
    }

    /// 等到沒有任何一次在跑。
    func waitUntilIdle() async {
        while cadence.running, let task { await task.value }
    }

    private func begin() {
        let startedAt = now()
        cadence.started(at: startedAt)
        let gen = generation
        let (home, read, cache) = (home, read, cache)
        task = Task.detached(priority: .utility) { [weak self] in
            let (live, history) = read?(home, startedAt) ?? cache.read(home: home, now: startedAt)
            await self?.finish(BoardSnapshot(live: live, history: history, updatedAt: startedAt),
                               generation: gen)
        }
    }

    private func finish(_ result: BoardSnapshot, generation gen: Int) {
        let again = cadence.finished()
        if gen == generation {
            snapshot = result
            onChange?(result)
        }
        if again, timer != nil { begin() }
    }
}
