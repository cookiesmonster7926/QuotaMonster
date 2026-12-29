import Foundation
import QuotaMonsterCore

/// `DataStore` 要的那一面。測試用替身換掉它，才不會真的執行 `rex`。
@MainActor
protocol RexPolling: AnyObject {
    var onOutcome: ((RexScanOutcome) -> Void)? { get set }
    func start()
    func stop()
}

/// 定時掃一次本機的 Rex。排程在 `RexSchedule`、解讀在 `RexScanOutcome`／`SessionOriginTracker`
/// （Core），這裡只有「怎麼執行」。`--dump` 與 `--probe-rex` 走同一支 `scan`。
///
/// ⚠️ 與 `RemoteMonitor` 同一個理由不放在 `refresh()` 裡：子行程的時間不可以算在那一拍上。
/// 只有真的 `start()` 過、而且偏好沒關掉的 `DataStore` 會建它 —— 診斷指令與離屏渲染不會啟動計時器。
///
/// ⚠️ 只讀：腳本是 `RexCommand.scanScript`，argv 帶 `--autostart=false`（不替使用者啟動 server）。
@MainActor
final class RexMonitor: RexPolling {

    /// 每一拍有結果時叫一次（沒裝 Rex 時也叫，內容是 `.missed(.notInstalled)`）。
    var onOutcome: ((RexScanOutcome) -> Void)?

    /// 找執行檔與掃一次。測試換成替身 —— 才不會真的執行 `rex`。
    typealias Find = @Sendable (URL) -> URL?
    typealias Scan = @Sendable (URL, URL, ProcessHandle) -> RexScanOutcome

    private let home: URL
    private let interval: TimeInterval
    private let find: Find
    private let scanOnce: Scan
    private var timer: Timer?
    private var schedule = RexSchedule()
    private var generation = 0
    /// 在途的 rex 行程，`stop()` 時收掉。
    private let running = RunningProcesses()

    init(home: URL,
         interval: TimeInterval = RexSchedule.interval,
         find: @escaping Find = { RexMonitor.executable(home: $0) },
         scan: @escaping Scan = { RexMonitor.scan($0, home: $1, running: $2) }) {
        self.home = home
        self.interval = interval
        self.find = find
        self.scanOnce = scan
    }

    func start() {
        guard timer == nil else { return }
        Self.sweepScratch(home: home, olderThan: 60)
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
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
        running.cancelAll()
        schedule = RexSchedule()
        generation += 1
    }

    func poll() {
        // `timer` nil：`stop()` 之後才輪到的那一拍。
        guard timer != nil else { return }
        let home = home
        switch schedule.next(now: Date(), find: { find(home) }) {
        case .busy:
            return
        case .disabled:
            onOutcome?(.missed(.notInstalled))
        case .scan(let exe):
            let gen = generation
            let running = running
            let scanOnce = scanOnce
            let handle = running.begin()
            DispatchQueue.global(qos: .utility).async { [weak self] in
                let outcome = scanOnce(exe, home, handle)
                running.end(handle)
                Task { @MainActor in
                    guard let self, gen == self.generation else { return }
                    self.schedule.finished()
                    self.onOutcome?(outcome)
                }
            }
        }
    }

    /// 掃一次（會卡住呼叫的執行緒，最多約 `RexCommand.timeout` 秒）。
    /// app、`--dump`、`--probe-rex` 同一支。
    ///
    /// - Parameters:
    ///   - keepStderr: 只有 `--probe-rex` 打開（它印 stderr 的長度，不印內容）。
    ///   - observe: 解讀之前看一眼原始的執行結果（exit code、bytes 數）。
    nonisolated static func scan(_ exe: URL, home: URL,
                                 running: ProcessHandle? = nil,
                                 keepStderr: Bool = false,
                                 observe: (HerdrRun) -> Void = { _ in }) -> RexScanOutcome {
        let run = runBlocking(exe, RexCommand.scanArguments, home: home, running: running,
                              keepStderr: keepStderr, timeout: RexCommand.timeout)
        observe(run)
        return RexScanOutcome(run)
    }

    /// 第一個存在而且可執行的候選路徑。nil ＝ 沒裝 Rex。
    nonisolated static func executable(home: URL) -> URL? {
        RexCommand.candidatePaths(home: home)
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// SECURITY：只寫在自己的 Application Support 底下，與 herdr 的分開。
    nonisolated static func scratchRoot(home: URL) -> URL {
        home.appendingPathComponent("Library/Application Support/QuotaMonster/rex")
    }

    /// 清掉上一次執行留下的暫存資料夾（app 在 rex 跑到一半時被結束、當掉）。
    /// 只刪超過 `olderThan` 秒的：同時在跑的 `--dump` 用的那個不碰。
    nonisolated static func sweepScratch(home: URL, olderThan age: TimeInterval) {
        let fm = FileManager.default
        let root = scratchRoot(home: home)
        guard let items = try? fm.contentsOfDirectory(at: root,
                                                      includingPropertiesForKeys: [.contentModificationDateKey])
        else { return }
        let cutoff = Date().addingTimeInterval(-age)
        for u in items {
            let m = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let m, m < cutoff { try? fm.removeItem(at: u) }
        }
    }

    /// 執行一次，最多等 `timeout`，超過就收掉。會卡住呼叫的執行緒。
    ///
    /// ⚠️ stdout 寫暫存檔不用 pipe（理由見 `RemoteMonitor.run`）；目錄 0700、檔案 0600，
    /// 裡面是分頁與行程的識別碼。stderr 預設丟掉：可能帶使用者取的名稱；
    /// `keepStderr` 時寫進同一個暫存資料夾（一起刪）。
    nonisolated static func runBlocking(_ exe: URL, _ args: [String], home: URL,
                                        environment: [String: String] = ProcessInfo.processInfo.environment,
                                        running: ProcessHandle? = nil,
                                        keepStderr: Bool = false,
                                        timeout: TimeInterval) -> HerdrRun {
        let launchFailed = HerdrRun(exitCode: nil, stdout: Data(), stderr: Data(),
                                    timedOut: false, launchFailed: true)
        let fm = FileManager.default
        let dir = scratchRoot(home: home).appendingPathComponent(UUID().uuidString)
        let outURL = dir.appendingPathComponent("out")
        defer { try? fm.removeItem(at: dir) }
        guard (try? fm.createDirectory(at: dir, withIntermediateDirectories: true,
                                       attributes: [.posixPermissions: 0o700])) != nil,
              fm.createFile(atPath: outURL.path, contents: nil,
                            attributes: [.posixPermissions: 0o600]),
              let out = try? FileHandle(forWritingTo: outURL) else { return launchFailed }
        defer { try? out.close() }
        let errURL = dir.appendingPathComponent("err")
        var err = FileHandle.nullDevice
        if keepStderr, fm.createFile(atPath: errURL.path, contents: nil,
                                     attributes: [.posixPermissions: 0o600]),
           let handle = try? FileHandle(forWritingTo: errURL) {
            err = handle
        }
        defer { if keepStderr { try? err.close() } }

        let p = Process()
        p.executableURL = exe
        p.arguments = args
        p.environment = RexCommand.environment(from: environment)
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = out
        p.standardError = err
        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }
        // 派出來到這裡之間被取消：不啟動。
        if running?.isCancelled == true { return launchFailed }
        do { try p.run() } catch { return launchFailed }
        running?.attach(p)
        defer { running?.detach() }
        var timedOut = false
        if done.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            p.terminate()
            // SIGTERM 收不掉就算了 —— 不在這裡無限等。
            _ = done.wait(timeout: .now() + 2)
        }
        return HerdrRun(exitCode: p.isRunning ? nil : p.terminationStatus,
                        stdout: (try? Data(contentsOf: outURL)) ?? Data(),
                        stderr: keepStderr ? (try? Data(contentsOf: errURL)) ?? Data() : Data(),
                        timedOut: timedOut, launchFailed: false)
    }
}
