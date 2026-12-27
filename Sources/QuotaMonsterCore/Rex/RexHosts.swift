import Foundation

/// Rex 連得到的一台主機（`rex hosts`）。
public struct RexHost: Equatable, Sendable {
    public let id: String
    /// 原樣的標籤。只拿來顯示與對勾選，**不拿去給 `-S`**。
    public let label: String
    /// 第一個過得了 `RexCommand.isValidHttpsAddress` 的位址。nil ＝ 這一版連不了它。
    public let httpsAddress: String?
    /// 它的位址全都是 `ssh://`（連不了的原因要講得出來）。
    public let sshOnly: Bool

    public init(id: String, label: String, httpsAddress: String?, sshOnly: Bool = false) {
        self.id = id
        self.label = label
        self.httpsAddress = httpsAddress
        self.sshOnly = sshOnly
    }
}

/// `rex hosts --json`。
///
/// 形狀〔實測 Rex 1.0.1〕：`{home:{label,…}, hosts:[{host:{id,label,endpoints:[str],…},…}], warnings:[]}`。
public struct RexHosts: Equatable, Sendable {
    /// 這台 Mac 在 Rex 裡叫什麼。nil ＝ 沒回報。
    public let homeLabel: String?
    public let hosts: [RexHost]

    public init(homeLabel: String?, hosts: [RexHost]) {
        self.homeLabel = homeLabel
        self.hosts = hosts
    }

    /// - Returns: nil ＝ 讀不懂。**不是「沒有主機」。**
    public static func parse(_ data: Data) -> RexHosts? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let home = root["home"] as? [String: Any],
              let entries = root["hosts"] as? [Any] else { return nil }
        let hosts: [RexHost] = entries.compactMap { entry in
            guard let host = (entry as? [String: Any])?["host"] as? [String: Any],
                  let id = host["id"] as? String,
                  let label = host["label"] as? String, !label.isEmpty else { return nil }
            let endpoints = (host["endpoints"] as? [Any] ?? []).compactMap { $0 as? String }
            return RexHost(id: id, label: label,
                           httpsAddress: endpoints.first(where: RexCommand.isValidHttpsAddress),
                           sshOnly: !endpoints.isEmpty
                               && endpoints.allSatisfy { $0.lowercased().hasPrefix("ssh://") })
        }
        // 有項目但一個都認不得 ＝ 格式變了。
        guard entries.isEmpty || !hosts.isEmpty else { return nil }
        return RexHosts(homeLabel: home["label"] as? String, hosts: hosts)
    }

    public static func read(_ run: HerdrRun) -> Result<RexHosts, RexMiss> {
        if let miss = RexMiss(run) { return .failure(miss) }
        guard let hosts = parse(run.stdout) else { return .failure(.unreadable) }
        return .success(hosts)
    }
}

extension RexMiss: Error {
    /// 行程本身有沒有成功。nil ＝ 成功（輸出讀不讀得懂是下一步的事）。
    fileprivate init?(_ run: HerdrRun) {
        if run.launchFailed { self = .launchFailed }
        else if run.timedOut { self = .timedOut }
        else if run.exitCode != 0 { self = .failed(run.exitCode) }
        else { return nil }
    }
}

/// 別台機器上掃到的東西。
public struct RexRemoteScan: Equatable, Sendable {
    /// 那台 server 的 `host_id`（同一個值 ＝ 看得到同一份檔案〔文件說 `server.status`〕）。nil ＝ 不知道。
    public let hostId: String?
    public let sessions: [RemoteSession]

    public init(hostId: String?, sessions: [RemoteSession]) {
        self.hostId = hostId
        self.sessions = sessions
    }
}

/// 別台機器上的一次掃描（`RexCommand.remoteScanScript`）變成面板認得的列。
///
/// ⚠️ 標題是使用者的內容：只留在記憶體裡給面板用，不寫檔、不進紀錄、不放進錯誤訊息。
public enum RexRemote {

    static let claudeApp = "claude-code"
    static let maxTitle = 200

    /// ⚠️ 腳本不帶回目錄，所以 `project` 一律 nil。
    ///
    /// - Returns: 失敗 ≠ 沒有 session。什麼都沒拿到、而且腳本裡有呼叫失敗或有 block 讀不懂，算失敗。
    public static func read(_ run: HerdrRun) -> Result<RexRemoteScan, RexMiss> {
        if let miss = RexMiss(run) { return .failure(miss) }
        guard let scan = RexScan.parse(run.stdout) else { return .failure(.unreadable) }
        let titles = titles(run.stdout)
        let rows: [RemoteSession] = scan.blocks.compactMap { block in
            // 那台 Rex 上也可能開著第三台主機的 pane：不算它的。任何一邊沒回報 host_id 就照收。
            if let server = scan.hostId, let theirs = block.hostId, server != theirs { return nil }
            let claude = block.records.filter { $0.app == claudeApp }
            guard !claude.isEmpty else { return nil }
            let pane = RexBlock(sessionId: block.sessionId, windowId: block.windowId,
                                blockId: block.blockId, hostId: block.hostId, records: claude)
            return RemoteSession(title: titles[PaneKey(session: block.sessionId, block: block.blockId)],
                                 project: nil, status: status(pane.state))
        }
        if rows.isEmpty, (scan.failedCalls ?? 0) > 0 || scan.skippedBlocks > 0 {
            return .failure(.unreadable)
        }
        return .success(RexRemoteScan(hostId: scan.hostId.flatMap { $0.isEmpty ? nil : $0 },
                                      sessions: rows))
    }

    private struct PaneKey: Hashable {
        let session: String
        let block: String
    }

    /// 標題另外讀一次原始的 JSON —— 本機那條路的型別（`RexScan`）不放使用者的內容。
    ///
    /// claude-code 的 root 紀錄的標題優先，沒有才用終端機（block）的。
    /// child 紀錄的標題是背景工作的名字，不是這個 session 的。
    private static func titles(_ data: Data) -> [PaneKey: String] {
        let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        var out: [PaneKey: String] = [:]
        for case let block as [String: Any] in root?["blocks"] as? [Any] ?? [] {
            guard let session = block["session_id"] as? String,
                  let id = block["block_id"] as? String else { continue }
            let records = (block["records"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }
            let own = records.first {
                $0["app"] as? String == claudeApp && ($0["id"] == nil || $0["id"] is NSNull)
            }
            out[PaneKey(session: session, block: id)] = title(own?["title"]) ?? title(block["title"])
        }
        return out
    }

    private static func title(_ value: Any?) -> String? {
        (value as? String).flatMap { HerdrOutput.clean($0, max: maxTitle) }
    }

    static func status(_ state: RexState) -> RemoteStatus {
        switch state {
        case .working: return .working
        case .done:    return .done
        case .idle:    return .idle
        case .blocked: return .blocked
        // 面板沒有「出錯」那一格。
        case .error:   return .unknown
        case .unknown: return .unknown
        }
    }
}
