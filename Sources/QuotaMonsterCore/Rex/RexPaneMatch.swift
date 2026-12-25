import Foundation

/// 一個本機 session 在 Rex 裡的位置。
public struct RexPane: Equatable, Sendable {
    public let blockId: String
    public let sessionId: String
    public let windowId: String?
    /// 整個 pane 的彙總狀態（`RexBlock.state`）。
    public let state: RexState

    public init(blockId: String, sessionId: String, windowId: String?, state: RexState) {
        self.blockId = blockId
        self.sessionId = sessionId
        self.windowId = windowId
        self.state = state
    }
}

/// 一個 session 為什麼沒有對上。
public enum RexUnmatched: Equatable, Sendable, CaseIterable {
    /// 兩個以上的 pane 都說是它 —— 不猜。
    case ambiguous
    /// 本機的掃描裡只有 child 紀錄帶這個 pid，root 沒有。
    case childOnly
    /// 本機的掃描裡沒有這個 pid（不在 Rex 裡、或那個 Claude Code 版本不回報狀態）。
    case noRecord
}

/// 註冊表的 session（pid）對回 Rex 的 pane。
public struct RexPaneMatch: Equatable, Sendable {
    public let panes: [Int32: RexPane]
    public let unmatched: [Int32: RexUnmatched]
    /// 別台主機（或不知道是哪台）的 block 數。它們的 pid 沒有拿來對。
    public let foreignBlocks: Int

    /// 對得上 ＝ 從 Rex 開的。nil ＝ 這份掃描答不出來，**不是**「一般終端機」。
    public func origin(of pid: Int32) -> SessionOrigin? {
        panes[pid] == nil ? nil : .rex
    }

    /// 只用 root 紀錄的 `owner.pid` 相等來對。
    ///
    /// ⚠️ `pids` 要由呼叫端先過 `ProcessLiveness`（pid 會被回收）。
    public static func match(pids: [Int32], scan: RexScan) -> RexPaneMatch {
        // 別台主機的 pid 與本機的行程無關，整個先拿掉。
        let local = scan.blocks.filter(scan.isLocal)
        var panes: [Int32: RexPane] = [:]
        var unmatched: [Int32: RexUnmatched] = [:]
        for pid in Set(pids) {
            let hits = local.filter { $0.root?.ownerPid == pid }
            if hits.count == 1, let b = hits.first {
                panes[pid] = RexPane(blockId: b.blockId, sessionId: b.sessionId,
                                     windowId: b.windowId, state: b.state)
            } else if hits.count > 1 {
                unmatched[pid] = .ambiguous
            } else {
                let elsewhere = local.contains { $0.records.contains { $0.ownerPid == pid } }
                unmatched[pid] = elsewhere ? .childOnly : .noRecord
            }
        }
        return RexPaneMatch(panes: panes, unmatched: unmatched,
                            foreignBlocks: scan.blocks.count - local.count)
    }
}

/// 沒對上的那些 session 到底跑在哪裡（只給診斷用，從父行程鏈的執行檔路徑看）。
public enum RexHosting: Equatable, Sendable, CaseIterable {
    case rex, herdr, desktopApp, other

    /// - Parameter ancestorPaths: 由近到遠。**最近的那一層說了算**：herdr 的 server
    ///   可能是從 Rex 的 pane 啟動的，它底下的 session 仍然是 herdr 的。
    public static func classify(ancestorPaths: [String]) -> RexHosting {
        for path in ancestorPaths {
            let name = (path as NSString).lastPathComponent
            if name == "herdr" { return .herdr }
            if name == "rex" { return .rex }
            if path.contains("/Claude.app/") { return .desktopApp }
        }
        return .other
    }
}
