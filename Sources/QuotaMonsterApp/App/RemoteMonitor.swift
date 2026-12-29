import Foundation
import QuotaMonsterCore

/// 問 herdr 遠端機器上的 session。判斷全部在 `RemoteTracker`／`HerdrOutput`（Core），這裡只有「怎麼執行」。
///
/// ⚠️ **刻意不在 `refresh()` 裡**（與 `ReleaseChecker` 同一個理由）：`refresh()` 3 秒一拍、穩態 62.8 毫秒
/// （規矩 47），而遠端一次 2–5 秒〔實測，見 `HerdrCommand.timeout`〕。這裡自己一個 2 秒的拍子，
/// 每拍只問 `RemoteTracker` 哪些到期了；每次執行都在背景執行緒，主執行緒不等。
///
/// ⚠️ 只有偏好打開時才存在（`DataStore.setShowsRemoteSessions`）。關掉 → `stop()`，一次 herdr 都不再執行。
@MainActor
final class RemoteMonitor {

    private(set) var tracker = RemoteTracker()
    /// 讀到新東西時叫一次（DataStore 拿去更新面板）。
    var onChange: ((RemoteTracker) -> Void)?

    private let home: URL
    private var timer: Timer?
    /// 每拍多久看一次哪些到期。實際讀的間隔由 `RemoteTracker` 決定（10 秒、退避到 60 秒）。
    static let tick: TimeInterval = 2

    /// 找執行檔與執行一次。測試換成替身 —— 才不會真的執行 `herdr`。
    typealias Find = @Sendable (URL) -> URL?
    typealias Run = @Sendable (URL, [String], URL, ProcessHandle) async -> HerdrRun

    private let find: Find
    private let execute: Run

    init(home: URL, find: Find? = nil, run: Run? = nil) {
        self.home = home
        // ⚠️ 不靠 PATH：GUI app 的 PATH 沒有 ~/.local/bin。
        self.find = find ?? { home in
            HerdrCommand.candidatePaths(home: home)
                .first { FileManager.default.isExecutableFile(atPath: $0.path) }
        }
        self.execute = run ?? { await RemoteMonitor.run($0, $1, home: $2, running: $3) }
    }

    /// 使用者取消勾選的機器：不讀、不畫，在途的 herdr 收掉。
    func hide(_ keys: Set<String>) {
        tracker.hide(keys)
        for (id, running) in processes where keys.contains(MachineCatalog.herdrKey(id)) {
            running.cancelAll()
            // 收掉的那一次不回報（見 `pollMachines`），「在途」記號要在這裡清，勾回來才讀得了。
            // 這台已經藏起來了：`agentsRead` 只清記號、不收內容。
            tracker.agentsRead(machineId: id, .failure(.timedOut), now: Date())
        }
        onChange?(tracker)
    }

    /// 從頭來的追蹤狀態，勾選留著。
    private func freshTracker() -> RemoteTracker {
        var t = RemoteTracker()
        t.hide(tracker.hiddenKeys)
        return t
    }

    func start() {
        guard timer == nil else { return }
        Self.sweepScratch(home: home, olderThan: 60)
        let t = Timer(timeInterval: Self.tick, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.poll() }
        }
        // .common：選單追蹤（面板開著）時也要走。
        RunLoop.main.add(t, forMode: .common)
        timer = t
        poll()
    }

    /// 停下來而且忘掉 —— 下次打開從「讀取中」開始，不畫關掉之前的舊資料。
    /// 還在途的 herdr 收掉（SIGTERM），就算它回來了結果也會被丟掉（`generation` 對不上）。
    /// 結束 app 時也走這裡（`DataStore.stop()`）—— code review：原本不停，結束時在途的 herdr 沒人收。
    func stop() {
        timer?.invalidate()
        timer = nil
        listProcesses.cancelAll()
        for running in processes.values { running.cancelAll() }
        tracker = freshTracker()
        generation += 1
        reportedMissing = false
        onChange?(tracker)
    }

    private var generation = 0
    private var reportedMissing = false
    /// 在途的 herdr 行程，`stop()` 時收掉。
    private let listProcesses = RunningProcesses()
    /// 一台一份（machine id）：取消勾選時只收那一台的。
    private var processes: [String: RunningProcesses] = [:]

    /// 這一拍該讀的都啟動，**不等它們**。
    func poll() {
        // `timer` nil：`stop()` 之後才輪到的那一拍。
        guard timer != nil else { return }
        let now = Date()
        guard let exe = find(home) else {
            // 沒裝 herdr：整區不畫（`RemoteView.hidden`）。每拍都看一次（只是三次 stat），
            // 裝了就接得上；但同一件事只通知一次，面板不必每 2 秒重畫。
            if !reportedMissing {
                reportedMissing = true
                tracker.machinesRead(.failure(.notInstalled), now: now)
                onChange?(tracker)
            }
            return
        }
        if reportedMissing {
            // 剛裝好：從頭來，機器清單馬上讀
            reportedMissing = false
            tracker = freshTracker()
        }
        let gen = generation
        if tracker.machineListDue(now: now) {
            tracker.machineListStarted(now: now)
            let handle = listProcesses.begin()
            Task {
                let result = await execute(exe, HerdrCommand.machineList, home, handle)
                listProcesses.end(handle)
                guard gen == generation else { return }
                tracker.machinesRead(HerdrOutput.machines(result), now: Date())
                onChange?(tracker)
                // 清單剛讀到：新的機器不等下一拍
                pollMachines(exe, gen: gen)
            }
        }
        pollMachines(exe, gen: gen)
    }

    private func pollMachines(_ exe: URL, gen: Int) {
        let now = Date()
        for id in tracker.dueMachines(now: now) {
            // 白名單過不了的 id 根本進不了 tracker（`HerdrOutput.machines` 已經擋掉）；這裡再擋一次是因為
            // 這一行就是「把字串交給另一個程式」的那一刻。
            guard let argv = HerdrCommand.agentList(machineId: id) else { continue }
            tracker.agentsStarted(machineId: id, now: now)
            let running = processes[id] ?? RunningProcesses()
            processes[id] = running
            let handle = running.begin()
            Task {
                let result = await execute(exe, argv, home, handle)
                running.end(handle)
                // 收掉的那一次回來是「失敗」，但那不是機器連不上：不記。
                guard gen == generation, !handle.isCancelled else { return }
                tracker.agentsRead(machineId: id, HerdrOutput.agents(result), now: Date())
                onChange?(tracker)
            }
        }
    }

    /// 執行一次 herdr，最多等 `HerdrCommand.timeout`。不丟錯：所有失敗都在 `HerdrRun` 裡。
    ///
    /// ⚠️ **stdout／stderr 寫到暫存檔，不用 pipe。** herdr 背後有常駐的 ssh（ControlMaster）。
    /// 〔實測 2026-10-20〕那些 ssh 是 herdr server 的子行程、不是這次 CLI 的，用 pipe 讀三次都 2 秒內回來；
    /// 但「這次 CLI 自己把 ssh 拉起來」的冷啟動沒量到 —— 那種情況下 ssh 會繼承 pipe 的寫入端，
    /// 讀到 EOF 要等它結束（ControlPersist 600 秒）。檔案沒有這個問題：行程結束就讀，誰還拿著都無所謂。
    ///
    /// ⚠️ 暫存檔放在**自己的** Application Support 底下（`herdr/<UUID>/`，讀完整個刪掉），不放 `$TMPDIR`：
    /// SECURITY.md 第 2 節對使用者說「只寫 `~/Library/Application Support/QuotaMonster/` 底下」。
    /// 目錄 0700、檔案 0600：裡面是別台機器的分頁標題與目錄名（code review：原本跟著 umask 是 0755／0644）。
    /// app 在 herdr 跑到一半時被結束或當掉，`defer` 不會跑 —— 殘留的由下次 `start()` 的 `sweepScratch` 清掉。
    nonisolated static func run(_ exe: URL, _ args: [String], home: URL, running: ProcessHandle? = nil,
                                timeout: TimeInterval = HerdrCommand.timeout) async -> HerdrRun {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .utility).async {
                cont.resume(returning: runBlocking(exe, args, home: home, running: running, timeout: timeout))
            }
        }
    }

    nonisolated static func scratchRoot(home: URL) -> URL {
        home.appendingPathComponent("Library/Application Support/QuotaMonster/herdr")
    }

    /// 刪掉上一次執行留下的暫存資料夾（app 在 herdr 跑到一半時被結束、當掉）。
    /// 只刪超過 `olderThan` 秒的：同時有另一個行程（例如 `--probe-remote`）正在用的那幾個不碰。
    /// 這個資料夾只有這個 app 寫。
    nonisolated static func sweepScratch(home: URL, olderThan age: TimeInterval) {
        let fm = FileManager.default
        let root = scratchRoot(home: home)
        guard let items = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey])
        else { return }
        let cutoff = Date().addingTimeInterval(-age)
        for u in items {
            let m = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let m, m < cutoff { try? fm.removeItem(at: u) }
        }
    }

    nonisolated private static func runBlocking(_ exe: URL, _ args: [String], home: URL,
                                                running: ProcessHandle?,
                                                timeout: TimeInterval) -> HerdrRun {
        let fm = FileManager.default
        let dir = scratchRoot(home: home).appendingPathComponent(UUID().uuidString)
        let outURL = dir.appendingPathComponent("out")
        let errURL = dir.appendingPathComponent("err")
        defer { try? fm.removeItem(at: dir) }
        let privateFile: [FileAttributeKey: Any] = [.posixPermissions: 0o600]
        guard (try? fm.createDirectory(at: dir, withIntermediateDirectories: true,
                                       attributes: [.posixPermissions: 0o700])) != nil,
              fm.createFile(atPath: outURL.path, contents: nil, attributes: privateFile),
              fm.createFile(atPath: errURL.path, contents: nil, attributes: privateFile),
              let out = try? FileHandle(forWritingTo: outURL),
              let err = try? FileHandle(forWritingTo: errURL) else {
            return HerdrRun(exitCode: nil, stdout: Data(), stderr: Data(), timedOut: false, launchFailed: true)
        }
        defer { try? out.close(); try? err.close() }

        let p = Process()
        p.executableURL = exe
        p.arguments = args
        // 不繼承任何輸入：沒人回答的互動提示不可以讓它掛著（OSAScriptNotifier 同一條）。
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = out
        p.standardError = err
        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }
        // 派出來到這裡之間被取消：不啟動。
        if running?.isCancelled == true {
            return HerdrRun(exitCode: nil, stdout: Data(), stderr: Data(), timedOut: false, launchFailed: true)
        }
        do { try p.run() } catch {
            return HerdrRun(exitCode: nil, stdout: Data(), stderr: Data(), timedOut: false, launchFailed: true)
        }
        running?.attach(p)
        defer { running?.detach() }
        var timedOut = false
        if done.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            p.terminate()
            // SIGTERM 收不掉就算了 —— 不在這裡無限等；Foundation 之後自己收屍。
            _ = done.wait(timeout: .now() + 2)
        }
        let stdout = (try? Data(contentsOf: outURL)) ?? Data()
        let stderr = (try? Data(contentsOf: errURL)) ?? Data()
        return HerdrRun(exitCode: p.isRunning ? nil : p.terminationStatus,
                        stdout: stdout, stderr: stderr, timedOut: timedOut, launchFailed: false)
    }
}

/// 一次派工的把手（herdr、rex、claude 的子行程都用它）。`cancel()` 可能比子行程啟動得早
/// （派出去了、背景佇列還沒跑到），所以要記住「已經取消」：`runBlocking` 在 `run()` 之前看一次，
/// `attach` 時再看一次。
final class ProcessHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var process: Process?

    var isCancelled: Bool { lock.withLock { cancelled } }

    /// SIGTERM。`runBlocking` 會等到它結束、照常刪暫存資料夾。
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

/// 在途的那幾次派工。主執行緒派工時 `begin()`、要收的時候 `cancelAll()`；背景跑完 `end()` —— 所以要鎖。
final class RunningProcesses: @unchecked Sendable {
    private let lock = NSLock()
    private var handles: [ObjectIdentifier: ProcessHandle] = [:]

    /// ⚠️ 要在**派工的當下**拿，不是等子行程啟動：`cancelAll()` 只收得到拿過把手的。
    func begin() -> ProcessHandle {
        let handle = ProcessHandle()
        lock.withLock { handles[ObjectIdentifier(handle)] = handle }
        return handle
    }

    func end(_ handle: ProcessHandle) {
        lock.withLock { _ = handles.removeValue(forKey: ObjectIdentifier(handle)) }
    }

    /// 收掉現在在途的每一次；之後新派的不受影響。
    func cancelAll() {
        let all = lock.withLock { Array(handles.values) }
        for handle in all { handle.cancel() }
    }
}
