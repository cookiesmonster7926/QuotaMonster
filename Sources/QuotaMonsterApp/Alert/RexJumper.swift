import Foundation
import QuotaMonsterCore

/// 按下「跳過去」之後做的事：先叫到前面（立刻有反應），是 Rex 的 session 就再到背景
/// 重掃一次、找掛著它的 app、切到那一個分頁。任何一步不成立就停在前面，不報錯、不重試。
///
/// 判斷在 `RexJump`（Core），這裡只有順序與執行。掃描走 `RexMonitor.scan`、子行程走
/// `RexMonitor.runBlocking` —— 與定時掃描同一支。
///
/// ⚠️ 後按的為準：每按一次，前一次還沒切的就作廢（不管這次按的是不是 Rex 的 session）。
@MainActor
final class RexJumper {

    /// 「叫到前面」那一步的結果。
    struct Front: Equatable, Sendable {
        let activated: Bool
        /// 叫到前面的是 Rex —— 只有這樣才去切分頁。
        let isRex: Bool
    }

    /// 背景那一段的下場。只有測試看它。
    enum Outcome: Equatable, Sendable {
        case switched
        case stayed(RexJumpStay)
        /// `session.select` 失敗（多半是 Remote Control 沒開）。
        case refused
        /// 被後一次按下作廢。
        case cancelled
        /// 超過 `deadline` 才查到要切哪裡。
        case expired
    }

    struct Press {
        let activated: Bool
        /// nil ＝ 這次一次 `rex` 都不執行。
        let followUp: Task<Outcome, Never>?
    }

    typealias Find = @Sendable () -> URL?
    typealias Scan = @Sendable (URL, ProcessHandle) -> RexScanOutcome
    typealias Run = @Sendable (URL, [String], ProcessHandle) -> HerdrRun

    private let enabled: @MainActor () -> Bool
    private let bringForward: @MainActor (Int32) -> Front
    private let find: Find
    private let scan: Scan
    private let run: Run
    private let deadline: TimeInterval
    private let running = RunningProcesses()

    /// - Parameters:
    ///   - enabled: 偏好「讀取 Rex 的 session 狀態」。
    ///   - deadline: 按下去多久之後就不切了（使用者早就在做別的事）。
    init(enabled: @escaping @MainActor () -> Bool,
         bringForward: @escaping @MainActor (Int32) -> Front,
         find: @escaping Find,
         scan: @escaping Scan,
         run: @escaping Run,
         deadline: TimeInterval) {
        self.enabled = enabled
        self.bringForward = bringForward
        self.find = find
        self.scan = scan
        self.run = run
        self.deadline = deadline
    }

    /// app 出貨的組法。`find` 與 `bringForward` 仍由呼叫端給：測試不可以碰到真的 rex 與視窗。
    /// - Parameter limit: 單一指令最多等多久，也是按下去多久之後就不切了。
    static func system(home: URL,
                       find: @escaping @Sendable (URL) -> URL?,
                       bringForward: @escaping @MainActor (Int32) -> Front,
                       limit: TimeInterval = RexCommand.timeout) -> RexJumper {
        RexJumper(
            enabled: { readsRex(home: home) },
            bringForward: bringForward,
            find: { find(home) },
            scan: { RexMonitor.scan($0, home: home, running: $1) },
            run: { RexMonitor.runBlocking($0, $1, home: home, running: $2, timeout: limit) },
            deadline: limit)
    }

    /// 按下去的當下讀偏好檔（設定頁改了就寫檔）。讀不到照預設，與 `DataStore` 同一條。
    static func readsRex(home: URL) -> Bool {
        (Preferences.load(Preferences.defaultURL(home: home)) ?? .empty).rexStatusOn
    }

    @discardableResult
    func press(pid: Int32) -> Press {
        running.cancelAll()
        let front = bringForward(pid)
        guard front.isRex, enabled(), let exe = find() else {
            return Press(activated: front.activated, followUp: nil)
        }
        let handle = running.begin()
        let running = running
        let scan = scan
        let run = run
        let until = Date().addingTimeInterval(deadline)
        let followUp = Task<Outcome, Never> {
            await withCheckedContinuation { done in
                // 子行程會卡住執行緒：不放在主執行緒，也不佔 Swift 的協作執行緒池。
                DispatchQueue.global(qos: .userInitiated).async {
                    let outcome = Self.follow(pid: pid, exe: exe, handle: handle,
                                              scan: scan, run: run, until: until)
                    running.end(handle)
                    done.resume(returning: outcome)
                }
            }
        }
        return Press(activated: front.activated, followUp: followUp)
    }

    private nonisolated static func follow(pid: Int32, exe: URL, handle: ProcessHandle,
                                           scan: Scan, run: Run, until: Date) -> Outcome {
        var found: RexScan?
        if case .scanned(let result) = scan(exe, handle) { found = result }
        var clients: [RexClient]?
        if found != nil {
            let list = run(exe, RexJump.clientListArguments, handle)
            if list.exitCode == 0 { clients = RexClient.parseList(list.stdout) }
        }
        let plan = RexJump.plan(pid: pid, scan: found, clients: clients)
        // 作廢的那一次，它的掃描與清單是被收掉的 —— 先看作廢，再看查到什麼。
        if handle.isCancelled { return .cancelled }
        switch plan {
        case .stay(let why):
            return .stayed(why)
        case .select(let target):
            if Date() > until { return .expired }
            return run(exe, RexJump.selectArguments(target), handle).exitCode == 0 ? .switched : .refused
        }
    }
}
