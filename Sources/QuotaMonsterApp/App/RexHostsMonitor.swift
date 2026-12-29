import Foundation
import QuotaMonsterCore

/// 問勾選的 Rex 主機上有哪些 Claude session。排程與解讀在 `RexHostsTracker`／`RexRemote`（Core），
/// 這裡只有「怎麼執行」。
///
/// - 主機清單（`rex hosts --json`，本機指令）每 60 秒一次
/// - 勾選的每台各自一個子行程，互不等待
/// - ⚠️ **沒勾的一次都不執行 `-S`**：清單裡可能有別人的共用機器
/// - ⚠️ `-S` 只給 https 位址（`RexCommand.remoteScanArguments`）；回來的輸出裡有分頁標題，
///   照 `RexMonitor.runBlocking` 寫 0600 的暫存檔、跑完就刪
/// - 「讀取 Rex 的 session 狀態」關掉時任何 `rex` 都不執行
///
/// 只有真的 `start()` 過的 `DataStore` 會建它（與 `RexMonitor` 同時建、同時收）。
@MainActor
final class RexHostsMonitor {

    typealias Find = @Sendable (URL) -> URL?
    typealias Run = @Sendable (URL, [String], URL, ProcessHandle, TimeInterval) -> HerdrRun

    private(set) var tracker = RexHostsTracker()
    /// 讀到新東西時叫一次。
    var onChange: ((RexHostsTracker) -> Void)?

    private let home: URL
    private let interval: TimeInterval
    private let find: Find
    private let run: Run
    private let now: () -> Date
    private var preferences = Preferences.empty
    private var timer: Timer?
    /// `stop()`（或整個重置）之後，先前派出去的結果不收。
    private var generation = 0
    private let listProcesses = RunningProcesses()
    /// 一台一份：取消勾選時只收那一台的。
    private var processes: [String: RunningProcesses] = [:]

    init(home: URL,
         tick: TimeInterval = 2,
         find: @escaping Find = { RexMonitor.executable(home: $0) },
         run: @escaping Run = { RexMonitor.runBlocking($0, $1, home: $2, running: $3, timeout: $4) },
         now: @escaping () -> Date = { Date() }) {
        self.home = home
        self.interval = tick
        self.find = find
        self.run = run
        self.now = now
    }

    /// 勾選改變時叫一次。取消勾選的那幾台，還在跑的行程收掉。
    func setPreferences(_ p: Preferences) {
        preferences = p
        guard p.rexStatusOn else { return reset() }
        for (key, running) in processes where !p.tickedMachineKeys.contains(key) {
            running.cancelAll()
        }
        tracker.select(p.tickedMachineKeys)
        onChange?(tracker)
        if timer != nil { poll() }
    }

    func start() {
        guard timer == nil else { return }
        RexMonitor.sweepScratch(home: home, olderThan: 60)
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
        reset()
    }

    /// 收掉在途的行程、忘掉讀到的東西（勾選留著）。
    private func reset() {
        generation += 1
        listProcesses.cancelAll()
        for running in processes.values { running.cancelAll() }
        let localHostId = tracker.localHostId
        tracker = RexHostsTracker()
        tracker.localHostId = localHostId
        tracker.select(preferences.tickedMachineKeys)
        onChange?(tracker)
    }

    /// 這一拍該讀的都啟動，**不等它們**。
    func poll() {
        // `timer` nil：`stop()` 之後才輪到的那一拍。
        guard timer != nil, preferences.rexStatusOn else { return }
        guard let exe = find(home) else {
            // 每拍都看一次（只是幾次 stat），裝了就接得上；同一件事只通知一次。
            if tracker.listFailure != .notInstalled {
                tracker.listRead(.failure(.notInstalled), now: now())
                onChange?(tracker)
            }
            return
        }
        if tracker.listDue(now: now()) {
            tracker.listStarted(now: now())
            dispatch(exe, RexCommand.hostsArguments, listProcesses, RexCommand.timeout) { monitor, result in
                monitor.tracker.listRead(RexHosts.read(result), now: monitor.now())
                // 清單剛讀到：勾選的機器不等下一拍
                monitor.pollHosts(exe)
            }
        }
        pollHosts(exe)
    }

    private func pollHosts(_ exe: URL) {
        for target in tracker.due(now: now()) {
            // tracker 只給驗證過的位址；這一行是「把字串交給另一個程式」的那一刻，再擋一次。
            guard let argv = RexCommand.remoteScanArguments(address: target.address) else { continue }
            let key = target.key
            let running = processes[key] ?? RunningProcesses()
            processes[key] = running
            let token = tracker.scanStarted(key, now: now())
            dispatch(exe, argv, running, RexCommand.remoteTimeout) { monitor, result in
                monitor.tracker.scanned(key, token: token, RexRemote.read(result), now: monitor.now())
            }
        }
    }

    /// 本機掃描給的 `host_id`（`RexScan.hostId`）。勾到的主機如果回報同一個，不重複算。
    func setLocalHostId(_ id: String) {
        guard tracker.localHostId != id else { return }
        tracker.localHostId = id
        onChange?(tracker)
    }

    private func dispatch(_ exe: URL, _ args: [String], _ running: RunningProcesses, _ timeout: TimeInterval,
                          then: @escaping @MainActor (RexHostsMonitor, HerdrRun) -> Void) {
        let home = home
        let run = run
        let gen = generation
        let handle = running.begin()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = run(exe, args, home, handle, timeout)
            running.end(handle)
            Task { @MainActor in
                guard let self, gen == self.generation else { return }
                then(self, result)
                self.onChange?(self.tracker)
            }
        }
    }
}
