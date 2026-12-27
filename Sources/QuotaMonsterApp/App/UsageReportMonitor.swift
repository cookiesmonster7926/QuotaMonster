import Foundation
import QuotaMonsterCore

/// `DataStore` 要的那一面。測試用替身換掉它，才不會真的執行 `claude`。
@MainActor
protocol UsageReportPolling: AnyObject {
    var onChange: (([ClaudeAccount], UsageReportTracker) -> Void)? { get set }
    func start()
    func stop()
}

/// 定時向 `claude` 要每個帳號的額度報表。排程在 `UsageReportTracker`、解讀在 `UsageReport`
/// （Core），這裡只有「怎麼執行」。
///
/// ⚠️ 與 `RexMonitor` 同一個理由不放在 `refresh()` 裡：一次約 4.7 秒〔實測 2026-12-28〕。
@MainActor
final class UsageReportMonitor: UsageReportPolling {

    /// 帳號清單變了、或某個帳號問完了的時候叫一次。
    var onChange: (([ClaudeAccount], UsageReportTracker) -> Void)?

    typealias Discover = @Sendable (URL) -> [ClaudeAccount]
    typealias Find = @Sendable (URL) -> URL?
    typealias Ask = @Sendable (URL, ClaudeAccount, URL, UsageReportHandle)
        -> Result<UsageReport, UsageReportFailure>

    /// 帳號清單多久重找一次。
    static let discoveryInterval: TimeInterval = 60

    private let home: URL
    private let tick: TimeInterval
    private let now: () -> Date
    private let discover: Discover
    private let find: Find
    private let askOnce: Ask
    private var timer: Timer?
    /// `start()` 到 `stop()` 之間。
    private var running = false
    private var tracker = UsageReportTracker()
    private var accounts: [ClaudeAccount] = []
    private var discoveredAt: Date?
    private var generation = 0
    /// 在途的那一次，`stop()` 時收掉。
    private var handle: UsageReportHandle?

    init(home: URL,
         tick: TimeInterval = 5,
         now: @escaping () -> Date = { Date() },
         discover: @escaping Discover = { UsageReportMonitor.accounts(home: $0) },
         find: @escaping Find = { UsageReportMonitor.executable(home: $0) },
         ask: @escaping Ask = { UsageReportMonitor.ask($0, account: $1, home: $2, handle: $3) }) {
        self.home = home
        self.tick = tick
        self.now = now
        self.discover = discover
        self.find = find
        self.askOnce = ask
    }

    func start() {
        guard !running else { return }
        running = true
        Self.sweepScratch(home: home, olderThan: 60)
        poll()
        let t = Timer(timeInterval: tick, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.poll() }
        }
        // .common：選單追蹤（面板開著）時也要走。
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        running = false
        timer?.invalidate()
        timer = nil
        handle?.cancel()
        handle = nil
        tracker = UsageReportTracker()
        accounts = []
        discoveredAt = nil
        generation += 1
    }

    /// 一拍。只有測試從外面叫它。
    ///
    /// ⚠️ 要看 `running`：計時器的那一拍是排進主執行緒的 Task，可能在 `stop()` 之後才輪到，
    /// 不擋的話停掉之後又啟動一個 `claude`。
    func poll() {
        guard running else { return }
        let time = now()
        var changed = false
        if discoveredAt.map({ time.timeIntervalSince($0) >= Self.discoveryInterval }) ?? true {
            let found = discover(home)
            changed = found != accounts
            accounts = found
            discoveredAt = time
        }
        guard let id = tracker.next(accounts: accounts.map(\.id), now: time),
              let account = accounts.first(where: { $0.id == id }) else {
            if changed { onChange?(accounts, tracker) }
            return
        }
        guard let exe = find(home) else {
            tracker.finished(id, .failure(.notInstalled), now: time)
            onChange?(accounts, tracker)
            return
        }
        if changed { onChange?(accounts, tracker) }
        let handle = UsageReportHandle()
        self.handle = handle
        let gen = generation
        let home = home
        let askOnce = askOnce
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = askOnce(exe, account, home, handle)
            Task { @MainActor in
                guard let self, gen == self.generation else { return }
                self.handle = nil
                self.tracker.finished(id, result, now: self.now())
                self.onChange?(self.accounts, self.tracker)
            }
        }
    }

    /// 不啟動計時器，每個帳號各問一次（會卡住呼叫的執行緒）。只給診斷用。
    func readOnce() -> UsageReportTracker {
        let found = discover(home)
        let exe = find(home)
        var reports = UsageReportTracker()
        for _ in found {
            guard let id = reports.next(accounts: found.map(\.id), now: now()),
                  let account = found.first(where: { $0.id == id }) else { break }
            let result = exe.map { askOnce($0, account, home, UsageReportHandle()) }
                ?? .failure(.notInstalled)
            reports.finished(id, result, now: now())
        }
        return reports
    }

    nonisolated static func accounts(home: URL) -> [ClaudeAccount] {
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: home.path)) ?? []
        return ClaudeAccount.discover(home: home, entries: entries) { try? Data(contentsOf: $0) }
    }

    /// 第一個存在而且可執行的候選路徑。nil ＝ 沒裝。
    nonisolated static func executable(home: URL) -> URL? {
        UsageReportCommand.candidatePaths(home: home)
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// 問一次（會卡住呼叫的執行緒，最多約 `UsageReportCommand.timeout` 秒）。
    nonisolated static func ask(_ exe: URL, account: ClaudeAccount, home: URL,
                                handle: UsageReportHandle) -> Result<UsageReport, UsageReportFailure> {
        let environment = UsageReportCommand.environment(from: ProcessInfo.processInfo.environment,
                                                         configDir: account.configDir)
        return UsageReport.outcome(runBlocking(exe, UsageReportCommand.arguments, home: home,
                                               environment: environment, handle: handle,
                                               timeout: UsageReportCommand.timeout))
    }

    /// 清掉上一次執行留下的暫存資料夾。只刪超過 `olderThan` 秒的。
    nonisolated static func sweepScratch(home: URL, olderThan age: TimeInterval) {
        let fm = FileManager.default
        let root = UsageReportCommand.scratchRoot(home: home)
        guard let items = try? fm.contentsOfDirectory(at: root,
                                                      includingPropertiesForKeys: [.contentModificationDateKey])
        else { return }
        let cutoff = Date().addingTimeInterval(-age)
        for u in items {
            let m = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let m, m < cutoff { try? fm.removeItem(at: u) }
        }
    }

    /// 執行一次，最多等 `timeout`，超過就收掉（只送 SIGTERM：被 SIGKILL 的 claude 下次啟動可能壞掉）。
    ///
    /// ⚠️ stdout 寫暫存檔不用 pipe（理由見 `RemoteMonitor.run`）；目錄 0700、檔案 0600。
    /// stderr 丟掉。
    nonisolated static func runBlocking(_ exe: URL, _ args: [String], home: URL,
                                        environment: [String: String], handle: UsageReportHandle,
                                        timeout: TimeInterval) -> HerdrRun {
        let launchFailed = HerdrRun(exitCode: nil, stdout: Data(), stderr: Data(),
                                    timedOut: false, launchFailed: true)
        let fm = FileManager.default
        let dir = UsageReportCommand.scratchRoot(home: home).appendingPathComponent(UUID().uuidString)
        let outURL = dir.appendingPathComponent("out")
        let cwd = UsageReportCommand.workingDirectory(home: home)
        let privateDir: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        defer { try? fm.removeItem(at: dir) }
        guard !handle.isCancelled,
              (try? fm.createDirectory(at: dir, withIntermediateDirectories: true,
                                       attributes: privateDir)) != nil,
              (try? fm.createDirectory(at: cwd, withIntermediateDirectories: true,
                                       attributes: privateDir)) != nil,
              fm.createFile(atPath: outURL.path, contents: nil,
                            attributes: [.posixPermissions: 0o600]),
              let out = try? FileHandle(forWritingTo: outURL) else { return launchFailed }
        defer { try? out.close() }

        let p = Process()
        p.executableURL = exe
        p.arguments = args
        p.environment = environment
        p.currentDirectoryURL = cwd
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }
        do { try p.run() } catch { return launchFailed }
        handle.attach(p)
        defer { handle.detach() }
        var timedOut = false
        if done.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            p.terminate()
            // SIGTERM 收不掉就算了 —— 不在這裡無限等。
            _ = done.wait(timeout: .now() + 2)
        }
        return HerdrRun(exitCode: p.isRunning ? nil : p.terminationStatus,
                        stdout: (try? Data(contentsOf: outURL)) ?? Data(),
                        stderr: Data(), timedOut: timedOut, launchFailed: false)
    }
}

/// 一次詢問的把手。`cancel()` 可能比子行程啟動得早，所以要記住「已經取消」。
final class UsageReportHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var process: Process?

    var isCancelled: Bool { lock.withLock { cancelled } }

    func cancel() {
        lock.withLock {
            cancelled = true
            if let process, process.isRunning { process.terminate() }
        }
    }

    func attach(_ p: Process) {
        lock.withLock {
            process = p
            if cancelled, p.isRunning { p.terminate() }
        }
    }

    func detach() { lock.withLock { process = nil } }
}
