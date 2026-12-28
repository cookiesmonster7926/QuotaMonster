import Foundation

/// 這一拍為什麼沒掃到 Rex。
public enum RexMiss: Equatable, Sendable {
    case notInstalled, launchFailed, timedOut
    /// rex 回了非 0（4 ＝ 連不上 server〔實測 Rex 1.0.1〕）。
    case failed(Int32?)
    case unreadable
}

/// 一次掃描的結果。**「沒掃到」不是「沒有 pane」。**
public enum RexScanOutcome: Equatable, Sendable {
    case scanned(RexScan)
    case missed(RexMiss)

    public init(_ run: HerdrRun) {
        if run.launchFailed { self = .missed(.launchFailed) }
        else if run.timedOut { self = .missed(.timedOut) }
        else if run.exitCode != 0 { self = .missed(.failed(run.exitCode)) }
        else if let scan = RexScan.parse(run.stdout) { self = .scanned(scan) }
        else { self = .missed(.unreadable) }
    }
}

extension RexScan {
    /// 「這份裡面沒有某個 pid」能不能當證據。有任何呼叫失敗、block 被丟掉、
    /// 或不知道哪些 block 是本機的，就不能。
    public var isComplete: Bool {
        hostId != nil && failedCalls == 0 && skippedBlocks == 0
    }
}

/// 一個活的 session 是哪一種環境、在 Rex 的哪裡。
public struct SessionPlacement: Equatable, Sendable {
    public let origin: SessionOrigin
    /// Rex pane 的彙總狀態與 block／session／window id。
    /// nil ＝ 不在 Rex、沒對到 pane、或太久沒掃到。
    public let rexPane: RexPane?
    /// true ＝ `rexPane` 是先前掃描留下的，最近一次沒掃到它。狀態可能過期。
    public let rexStale: Bool

    public init(origin: SessionOrigin, rexPane: RexPane?, rexStale: Bool) {
        self.origin = origin
        self.rexPane = rexPane
        self.rexStale = rexStale
    }
}

/// 把一次次的 Rex 掃描與行程鏈的證據合成每個 session 的 `SessionPlacement`。
///
/// ⚠️ Rex 沒掃到（沒裝、server 沒開、逾時、部分呼叫失敗）時**不可以**把原本在 Rex 的
/// session 改判成別的：沿用上一次的，連續超過 `graceScans` 次才降成「不知道」。
public struct SessionOriginTracker: Sendable {

    /// 連續幾次沒掃到仍沿用。3 秒一拍 ＝ 30 秒。
    /// 〔推論〕沒有量過 Rex 掃描連續失敗通常多長；取一個蓋得過單次高負載逾時（5 秒）的值。
    public static let graceScans = 10

    private struct Held: Sendable {
        /// nil ＝ 寬限用完了。
        var pane: RexPane?
        var missed: Int
    }

    private var held: [Int32: Held] = [:]
    private var evidence: [Int32: (startedAt: Date, value: HostEvidence)] = [:]

    public init() {}

    /// 使用者把掃描關掉了：不會再有下一次掃描，pane 的證據當場作廢。
    ///
    /// 結果與寬限用完相同：行程鏈自己說是 Rex 的仍是 Rex（沒有 pane 狀態），其他「曾經對上 pane」的
    /// 是「不知道」；從沒對上過的不受影響。
    public mutating func scanningStopped() {
        for pid in held.keys { held[pid]?.pane = nil }
    }

    /// 「跳過去」叫不到任何 app 的行程（例如 herdr 裡的：鏈上只有背景的 server）。
    /// 判法與按下去的當下同一支。還沒收過證據的不在裡面：不知道不等於跳不過去。
    public var unreachable: Set<Int32> {
        Set(evidence.compactMap { pid, found in
            ActivationPlan.decide(evidence: found.value) == .nothing ? pid : nil
        })
    }

    /// 一次掃描回來了。
    /// - Parameter pids: 現在活著的 session（要先過 `ProcessLiveness`）。
    public mutating func scanned(_ outcome: RexScanOutcome, pids: [Int32]) {
        var panes: [Int32: RexPane] = [:]
        var absenceIsEvidence = false
        if case .scanned(let scan) = outcome {
            panes = RexPaneMatch.match(pids: pids, scan: scan).panes
            absenceIsEvidence = scan.isComplete
        }
        for pid in pids {
            if let pane = panes[pid] {
                held[pid] = Held(pane: pane, missed: 0)
            } else if absenceIsEvidence {
                held[pid] = nil
            } else if var old = held[pid] {
                old.missed += 1
                if old.missed > Self.graceScans { old.pane = nil }
                held[pid] = old
            }
        }
    }

    /// - Parameter gather: 收一個 session 的行程鏈證據。每個行程只叫一次。
    /// - Returns: sessionId → placement。不在 `sessions` 裡的就忘掉。
    public mutating func placements(for sessions: [LiveSession],
                                    gather: (ClaudeSession) -> HostEvidence) -> [String: SessionPlacement] {
        var out: [String: SessionPlacement] = [:]
        var seen: [Int32: (startedAt: Date, value: HostEvidence)] = [:]
        for live in sessions {
            let s = live.session
            let value: HostEvidence
            if let cached = evidence[s.pid], cached.startedAt == s.startedAt {
                value = cached.value
            } else {
                // 新的行程（或 pid 被回收）：上一個行程的 pane 不算它的。
                if evidence[s.pid] != nil { held[s.pid] = nil }
                value = gather(s)
            }
            seen[s.pid] = (s.startedAt, value)
            out[s.sessionId] = Self.placement(held: held[s.pid], evidence: value)
        }
        // 只忘掉「曾經在清單裡、現在不在了」的。掃描結果可能比第一次 `placements` 早到。
        for pid in evidence.keys where seen[pid] == nil { held[pid] = nil }
        evidence = seen
        return out
    }

    private static func placement(held: Held?, evidence: HostEvidence) -> SessionPlacement {
        guard let held else {
            return SessionPlacement(origin: .resolve(hasRexPane: false, evidence: evidence),
                                    rexPane: nil, rexStale: false)
        }
        if let pane = held.pane {
            return SessionPlacement(origin: .resolve(hasRexPane: true, evidence: evidence),
                                    rexPane: pane, rexStale: held.missed > 0)
        }
        // 寬限用完：掃描的證據作廢。只有行程鏈自己說是 Rex 才還是 Rex，其他是「不知道」。
        return SessionPlacement(origin: evidence.hosting == .rex ? .rex : .unknown,
                                rexPane: nil, rexStale: false)
    }
}
