import Foundation
import QuotaMonsterCore

/// 最近一輪為什麼沒更新成。
enum UsageLedgerFailure: Equatable, Sendable {
    /// 紀錄資料夾不在或列不出來。
    case projectsMissing
    /// 帳本的存檔位置在紀錄資料夾或 `.claude` 底下。
    case forbiddenLocation
    /// 讀寫失敗。
    case io
}

/// `updatedAt` 是做出那份結果的那一輪**開始**的時刻：之後寫進紀錄的用量不保證有算到。
enum UsageLedgerState<Value: Sendable>: Sendable {
    /// 第一次整理中，還沒有任何結果。
    case preparing
    case ready(Value, updatedAt: Date)
    /// 手上有結果，但最近一輪沒更新成。`updatedAt` nil ＝ 不知道它多舊
    /// （這次啟動還沒成功掃過，結果來自以前存下的帳本）。
    case stale(Value, updatedAt: Date?, UsageLedgerFailure)
    /// 從沒成功過。
    case unavailable(UsageLedgerFailure)

    /// nil ＝ 不知道，不是用了 0。
    var value: Value? {
        switch self {
        case .ready(let value, _), .stale(let value, _, _): value
        case .preparing, .unavailable: nil
        }
    }

    var updatedAt: Date? {
        switch self {
        case .ready(_, let at): at
        case .stale(_, let at, _): at
        case .preparing, .unavailable: nil
        }
    }

    var failure: UsageLedgerFailure? {
        switch self {
        case .stale(_, _, let failure), .unavailable(let failure): failure
        case .preparing, .ready: nil
        }
    }
}

/// 在背景定期更新用量帳本，把結果交出去。
///
/// 一輪＝`TokenUsageUpdater.update` → `ProjectMemory.grouping` → `build`，依序（前兩步共用同一把鎖），
/// 整輪在 `.utility` 的背景工作裡；帳本是那個工作的區域變數，做完就釋放。
///
/// - 有人看：60 秒一輪；打開的那一刻要一次（離上次不到 15 秒不重跑）
/// - 沒人看：15 分鐘一輪
/// - 同時只有一輪
@MainActor
final class UsageLedgerMonitor<Value: Sendable> {

    typealias Update = @Sendable (_ projects: URL, _ store: URL) async throws
        -> (ledger: TokenLedger, stats: TokenUpdateStats)
    /// 把帳本變成結果。在背景叫。
    typealias Build = @Sendable (TokenLedger, ProjectGrouping) -> Value
    typealias Fingerprint = @Sendable (_ projects: URL) -> Int?
    /// 只讀存好的帳本，不掃紀錄檔。
    typealias Load = @Sendable (_ projects: URL, _ store: URL) async throws -> TokenLedger

    private enum Outcome: Sendable {
        /// `mark`：這一輪讀得完整時，開始讀之前的紀錄檔指紋。
        case built(Value, projectsMissing: Bool, mark: Int?)
        /// 紀錄檔跟上次完整成功時一樣，帳本沒載。
        case unchanged
        case failed(UsageLedgerFailure)
        /// 別人拿著鎖、或被取消：狀態不動。
        case skipped
        /// 只用帳本重做出來的（`rebuild`）：資料的時刻與新舊照原本的。
        case rebuilt(Value)
        case rebuildFailed
    }

    /// 狀態換了的時候叫一次（`stop()` 不叫）。
    var onChange: ((UsageLedgerState<Value>) -> Void)?
    private(set) var state = UsageLedgerState<Value>.preparing

    private let home: URL
    private let store: URL
    private let tick: TimeInterval
    private let now: () -> Date
    private let update: Update
    private let fileSystem: ProjectFileSystem
    private let fingerprint: Fingerprint
    private let load: Load
    private let build: Build
    private var cadence = MonitorCadence(watchedEvery: 60, idleEvery: 900, openGap: 15)
    private var timer: Timer?
    private var task: Task<Void, Never>?
    /// `stop()` 之後，先前派出去的結果不收。
    private var generation = 0
    /// 手上這份結果對應的指紋。nil ＝ 下一輪一定要跑。
    private var settled: Int?
    /// 手上這一輪收完之後要重做結果、要補一次掃描。
    private var rebuildWanted = false
    private var scanWanted = false

    /// - Parameters:
    ///   - store: 帳本的資料夾；nil ＝ 正式的位置。
    ///   - build: 結果不可以跟「現在幾點」有關：紀錄沒變的那幾輪不會重叫它。
    init(home: URL,
         store: URL? = nil,
         tick: TimeInterval = 5,
         now: @escaping () -> Date = { Date() },
         update: @escaping Update = { projects, store in
             let done = try await TokenUsageUpdater.update(projects: projects, store: store)
             return (done.ledger, done.stats)
         },
         fileSystem: ProjectFileSystem = .disk,
         fingerprint: @escaping Fingerprint = { LogFingerprint.of($0, zone: TimeZone.current.identifier) },
         load: @escaping Load = { try await TokenUsageUpdater.load(projects: $0, store: $1) },
         build: @escaping Build) {
        self.home = home
        self.store = store ?? TokenUsageUpdater.defaultStore(home: home)
        self.tick = tick
        self.now = now
        self.update = update
        self.fileSystem = fileSystem
        self.fingerprint = fingerprint
        self.load = load
        self.build = build
    }

    /// `build` 照的設定換了：用存好的帳本重做一份結果，不掃紀錄檔，帳本做完就放掉。
    /// 有一輪在跑就排在它後面；手上沒有結果就不用做（下一輪本來就照新的設定）。
    func rebuild() {
        guard timer != nil else { return }
        if cadence.running {
            rebuildWanted = true
        } else if state.value != nil {
            beginRebuild()
        }
    }

    /// 有一輪還沒收完（含 `stop()` 之後還在收尾的那一輪）。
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

    /// 取消在途的那一輪（已讀的部分 `TokenUsageUpdater` 照常存檔），手上的結果丟掉。
    func stop() {
        timer?.invalidate()
        timer = nil
        generation += 1
        task?.cancel()
        cadence.forget()
        state = .preparing
        settled = nil
        rebuildWanted = false
        scanWanted = false
    }

    /// 有沒有人在看（面板或視窗開著）。
    func setWatched(_ watched: Bool) {
        if cadence.setWatched(watched, now: now()), timer != nil { begin() }
    }

    /// 一拍。
    func poll() {
        // `timer` nil：`stop()` 之後才輪到的那一拍。
        guard timer != nil, cadence.isDue(now: now()) else { return }
        begin()
    }

    /// 等到沒有任何一輪在跑（結束 app 前讓取消的那一輪把讀到的存完）。
    func waitUntilIdle() async {
        while cadence.running, let task { await task.value }
    }

    private func begin() {
        let startedAt = now()
        cadence.started(at: startedAt)
        scanWanted = false
        let gen = generation
        let (home, store, update, fileSystem, build) = (home, store, update, fileSystem, build)
        let (fingerprint, settled) = (fingerprint, settled)
        task = Task.detached(priority: .utility) { [weak self] in
            let outcome = await Self.round(home: home, store: store, update: update,
                                           fileSystem: fileSystem, fingerprint: fingerprint,
                                           settled: settled, build: build)
            await self?.finish(outcome, generation: gen, startedAt: startedAt)
        }
    }

    private func beginRebuild() {
        rebuildWanted = false
        cadence.borrowed()
        // 重做的結果不用這個時刻。
        let startedAt = now()
        let gen = generation
        let (home, store, load, fileSystem, build) = (home, store, load, fileSystem, build)
        task = Task.detached(priority: .utility) { [weak self] in
            let outcome = await Self.rework(home: home, store: store, load: load,
                                            fileSystem: fileSystem, build: build)
            await self?.finish(outcome, generation: gen, startedAt: startedAt)
        }
    }

    private nonisolated static func rework(home: URL, store: URL, load: Load,
                                           fileSystem: ProjectFileSystem, build: Build) async -> Outcome {
        let projects = home.appendingPathComponent(".claude/projects", isDirectory: true)
        do {
            let ledger = try await load(projects, store)
            if Task.isCancelled { return .skipped }
            let grouping = ProjectMemory.grouping(of: ledger.workingDirectories, home: home.path,
                                                  store: store, projects: projects,
                                                  fileSystem: fileSystem).grouping
            return .rebuilt(build(ledger, grouping))
        } catch {
            return .rebuildFailed
        }
    }

    private nonisolated static func round(home: URL, store: URL, update: Update,
                                          fileSystem: ProjectFileSystem, fingerprint: Fingerprint,
                                          settled: Int?, build: Build) async -> Outcome {
        let projects = home.appendingPathComponent(".claude/projects", isDirectory: true)
        // 一定要在讀之前取：讀的途中寫進去的，下一輪才看得出來。
        let mark = fingerprint(projects)
        if let mark, mark == settled { return .unchanged }
        do {
            let (ledger, stats) = try await update(projects, store)
            if Task.isCancelled { return .skipped }
            // 掃不到又沒有歷史：不可以組出一份「全是 0」的結果。
            if stats.projectsMissing, ledger.count == 0 { return .failed(.projectsMissing) }
            // 記憶出什麼事，歸類都照樣完整可用，不看它的 failure。
            let grouping = ProjectMemory.grouping(of: ledger.workingDirectories, home: home.path,
                                                  store: store, projects: projects,
                                                  fileSystem: fileSystem).grouping
            // 有讀不到的東西：下一輪要再試，不可以因為指紋沒變就省掉。
            let complete = !stats.projectsMissing && stats.filesUnreadable == 0
                && stats.foldersUnreadable == 0
            return .built(build(ledger, grouping), projectsMissing: stats.projectsMissing,
                          mark: complete ? mark : nil)
        } catch TokenStoreError.busy {
            return .skipped
        } catch TokenStoreError.forbiddenLocation {
            return .failed(.forbiddenLocation)
        } catch {
            return .failed(.io)
        }
    }

    private func finish(_ outcome: Outcome, generation gen: Int, startedAt: Date) {
        if cadence.finished() { scanWanted = true }
        if gen == generation { apply(outcome, startedAt: startedAt) }
        guard timer != nil else { return }
        // 重做排在補掃前面：先讓畫面換成新的設定。
        if rebuildWanted, state.value != nil {
            beginRebuild()
        } else {
            rebuildWanted = false
            if scanWanted { begin() }
        }
    }

    private func apply(_ outcome: Outcome, startedAt: Date) {
        switch outcome {
        case .built(let value, let projectsMissing, let mark):
            settled = mark
            state = projectsMissing
                ? .stale(value, updatedAt: state.updatedAt, .projectsMissing)
                : .ready(value, updatedAt: startedAt)
        case .unchanged:
            // 手上的結果到這一刻仍然是對的。
            guard let value = state.value else { return }
            state = .ready(value, updatedAt: startedAt)
        case .failed(let failure):
            settled = nil
            state = state.value.map { .stale($0, updatedAt: state.updatedAt, failure) }
                ?? .unavailable(failure)
        case .skipped:
            return
        case .rebuilt(let value):
            switch state {
            case .ready(_, let at): state = .ready(value, updatedAt: at)
            case .stale(_, let at, let failure): state = .stale(value, updatedAt: at, failure)
            case .preparing, .unavailable: return
            }
        case .rebuildFailed:
            // 手上的照舊（還是舊設定做的）；下一輪不可以因為指紋沒變就省掉。
            settled = nil
            return
        }
        onChange?(state)
    }
}
