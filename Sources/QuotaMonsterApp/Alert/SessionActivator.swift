import AppKit
import Darwin
import QuotaMonsterCore

/// 「跳過去」實際做的事：把擁有那個 session 的 app 叫到前面。
///
/// 能力邊界見 `OwningApplicationResolver` 的註解 —— 指定視窗或分頁在這台機器上
/// 需要 Accessibility 與 Screen Recording 兩個授權，而且**在三個真實 session 裡
/// 有兩個仍然無效**（它們根本沒有 tty）。所以按鈕只做 app 層級的啟用，
/// 面板上同時顯示 session 自己的名字（`usage-c9`），讓使用者知道該找哪個分頁。
///
/// Rex 的 session 是例外做法：它的父行程鏈上沒有任何 GUI app，所以照來源直接啟用 Rex
/// （`SessionOrigin.activationBundleId`），再由 `RexJumper` 在背景切到它的分頁。
@MainActor
enum SessionActivator {

    /// 整個 app 共用一個：「後按的為準」要靠它記得前一次。只有接線測試換掉它。
    static var jumper = RexJumper.system(
        home: FileManager.default.homeDirectoryForCurrentUser,
        find: { RexMonitor.executable(home: $0) },
        bringForward: {
            bringToFront(pid: $0, evidence: { hostEvidence(pid: $0, entrypoint: nil) },
                         raise: raise)
        })

    /// 「跳過去」。提醒卡呼叫它；面板的列也要呼叫這一支。
    ///
    /// - Returns: 有沒有把 app 叫到前面。切分頁在背景做，成不成不影響這個值。
    @discardableResult
    static func activate(pid: Int32) -> Bool {
        jumper.press(pid: pid).activated
    }

    /// ⚠️ **在按下去的當下才解析，不要在建面板時就算好。**
    /// 擁有者是從活的行程樹推出來的，快取起來會過期，然後把一個被回收的 pid
    /// 叫到前面 —— 那不只是沒反應，是叫錯 app。
    static func bringToFront(pid: Int32, evidence: (Int32) -> HostEvidence,
                             raise: (ActivationPlan, Int32) -> Bool) -> RexJumper.Front {
        // 來源也在按下去的當下判。這裡只看行程鏈就夠：要啟用別的 app 的只有 Rex，
        // 而 Rex 的 pane 底下的行程鏈一定走得到它的 server。
        // 做哪一件事由 Core 決定（`ActivationPlan`，有測試）；這裡只照做。
        let plan = ActivationPlan.decide(evidence: evidence(pid))
        return RexJumper.Front(activated: raise(plan, pid), isRex: RexJump.applies(to: plan))
    }

    /// 照 `plan` 把 app 叫到前面。測試不呼叫它：會真的啟用別的 app。
    private static func raise(_ plan: ActivationPlan, pid: Int32) -> Bool {
        let app: NSRunningApplication?
        switch plan {
        case .bundle(let bundleId):
            app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).first
        case .ancestorApp:
            app = resolver.owningPid(of: pid).flatMap { NSRunningApplication(processIdentifier: $0) }
        case .nothing:
            app = nil
        }
        return app.map(bringForward) ?? false
    }

    private static func bringForward(_ app: NSRunningApplication) -> Bool {
        // macOS 14+ 的協作式轉移，比硬搶可靠。
        NSApp.yieldActivation(to: app)
        // `[]` 而不是 `.activateAllWindows`：前者把主視窗帶到前面，正是
        // 「跳到這個 session」的意思；後者會把 VS Code 每一個視窗都攤開，
        // 反而弄丟順序。`.activateIgnoringOtherApps` 從 macOS 14 起無效，不要傳。
        return app.activate(options: [])

        // 不要用 `app.isActive` 或 `frontmostApplication` 去驗證有沒有成功 ——
        // 兩者都是過期的快照，實測會騙人。真的需要確認就聽
        // `NSWorkspace.shared.notificationCenter` 的 didActivateApplication。
    }

    nonisolated private static var resolver: OwningApplicationResolver {
        OwningApplicationResolver(parentOf: parentPid, isApplication: isApplication)
    }

    /// 判來源要的行程鏈證據。「跳過去」、`DataStore` 與 `--dump` 同一支。
    nonisolated static func hostEvidence(pid: Int32, entrypoint: String?) -> HostEvidence {
        HostEvidence.gather(pid: pid, entrypoint: entrypoint, resolver: resolver,
                            pathOf: executablePath)
    }

    nonisolated static func executablePath(_ pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// 這個 pid 是不是一個 GUI app。
    ///
    /// bundle 裡的 helper（`Code Helper (Plugin)` 之類）會回 false ——
    /// 停在它身上的話，activate 會對一個沒有視窗的行程呼叫，什麼都不會發生。
    nonisolated static func isApplication(_ pid: Int32) -> Bool {
        NSRunningApplication(processIdentifier: pid)
            .map { $0.activationPolicy != .prohibited } ?? false
    }

    /// 取父行程。跟 `ProcessLiveness.processStartTime` 是同一次 sysctl 的形狀，
    /// **不生 `ps`** —— 為了一顆按鈕 fork 一個行程不划算，而且會把 UI 卡住。
    nonisolated static func parentPid(_ pid: Int32) -> Int32? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0,
              size > 0, info.kp_proc.p_pid == pid else { return nil }
        let ppid = info.kp_eproc.e_ppid
        return ppid > 0 ? ppid : nil
    }
}
