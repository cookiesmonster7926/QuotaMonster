import Foundation
import QuotaMonsterCore

/// 定時掃一次本機的 Rex。排程在 `RexSchedule`、解讀在 `RexScanOutcome`／`SessionOriginTracker`
/// （Core），這裡只有「怎麼執行」。`--dump` 走同一支 `runBlocking`。
///
/// ⚠️ 與 `RemoteMonitor` 同一個理由不放在 `refresh()` 裡：子行程的時間不可以算在那一拍上。
/// 只有 `DataStore.start()` 會建它 —— 診斷指令與離屏渲染不會啟動計時器。
///
/// ⚠️ 只讀：腳本是 `RexCommand.scanScript`，argv 帶 `--autostart=false`（不替使用者啟動 server）。
@MainActor
final class RexMonitor {

    /// 每一拍有結果時叫一次（沒裝 Rex 時也叫，內容是 `.missed(.notInstalled)`）。
    var onOutcome: ((RexScanOutcome) -> Void)?

    private let home: URL
    private var timer: Timer?
    private var schedule = RexSchedule()
    private var generation = 0
    /// 在途的 rex 行程，`stop()` 時收掉。
    private let running = RunningProcesses()

    init(home: URL) { self.home = home }

    func start() {
        guard timer == nil else { return }
        Self.sweepScratch(home: home, olderThan: 60)
        poll()
        let t = Timer(timeInterval: RexSchedule.interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.poll() }
        }
        // .common：選單追蹤（面板開著）時也要走。
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        running.terminateAll()
        schedule = RexSchedule()
        generation += 1
    }

    private func poll() {
        let home = home
        switch schedule.next(now: Date(), find: { Self.executable(home: home) }) {
        case .busy:
            return
        case .disabled:
            onOutcome?(.missed(.notInstalled))
        case .scan(let exe):
            let gen = generation
            let running = running
            DispatchQueue.global(qos: .utility).async { [weak self] in
                let outcome = Self.scan(exe, home: home, running: running)
                Task { @MainActor in
                    guard let self, gen == self.generation else { return }
                    self.schedule.finished()
                    self.onOutcome?(outcome)
                }
            }
        }
    }

    /// 掃一次（會卡住呼叫的執行緒，最多約 `RexCommand.timeout` 秒）。app 與 `--dump` 同一支。
    nonisolated static func scan(_ exe: URL, home: URL,
                                 running: RunningProcesses? = nil) -> RexScanOutcome {
        RexScanOutcome(runBlocking(exe, RexCommand.scanArguments, home: home, running: running,
                                   timeout: RexCommand.timeout))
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
    /// 裡面是分頁與行程的識別碼。stderr 丟掉：沒有人讀它，而且可能帶使用者取的名稱。
    nonisolated static func runBlocking(_ exe: URL, _ args: [String], home: URL,
                                        environment: [String: String] = ProcessInfo.processInfo.environment,
                                        running: RunningProcesses? = nil,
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

        let p = Process()
        p.executableURL = exe
        p.arguments = args
        p.environment = RexCommand.environment(from: environment)
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }
        do { try p.run() } catch { return launchFailed }
        running?.add(p)
        defer { running?.remove(p) }
        var timedOut = false
        if done.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            p.terminate()
            // SIGTERM 收不掉就算了 —— 不在這裡無限等。
            _ = done.wait(timeout: .now() + 2)
        }
        return HerdrRun(exitCode: p.isRunning ? nil : p.terminationStatus,
                        stdout: (try? Data(contentsOf: outURL)) ?? Data(), stderr: Data(),
                        timedOut: timedOut, launchFailed: false)
    }
}
