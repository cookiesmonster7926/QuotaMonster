import Foundation

/// 勾選的一台 Rex 主機目前讀到什麼。
public struct RexHostReading: Equatable, Sendable {
    public let key: String
    public let label: String
    /// nil ＝ 從沒讀到過（**不是**「沒有 session」）。失敗時是上一次讀到的。
    public let sessions: [RemoteSession]?
    public let lastOkAt: Date?
    /// 最近一次讀失敗的原因。nil ＝ 最近一次成功、或還沒讀完過。
    public let failure: RexMiss?

    public init(key: String, label: String, sessions: [RemoteSession]?, lastOkAt: Date?, failure: RexMiss?) {
        self.key = key
        self.label = label
        self.sessions = sessions
        self.lastOkAt = lastOkAt
        self.failure = failure
    }
}

/// 這一拍該掃的一台。
public struct RexHostTarget: Equatable, Sendable {
    public let key: String
    /// 清單裡的原樣標籤：回報結果時帶回來。
    public let label: String
    /// `-S` 要的 https 位址。
    public let address: String

    public init(key: String, label: String, address: String) {
        self.key = key
        self.label = label
        self.address = address
    }
}

/// 什麼時候讀 Rex 的主機清單、哪幾台該掃。純的：「現在」從外面傳進來，執行在 App 層。
///
/// ⚠️ 要掃的主機一定同時滿足：在清單裡、使用者勾了、不是這台、有合格的 https 位址。
/// 偏好檔裡的字串與主機標籤永遠不會被拿去當 `-S` 的值。
public struct RexHostsTracker: Sendable {

    public static let listInterval: TimeInterval = 60

    private struct State: Sendable {
        var sessions: [RemoteSession]?
        /// 上一次讀到的那台的 `host_id`。讀失敗時留著。
        var hostId: String?
        var lastOkAt: Date?
        var failure: RexMiss?
        var failures = 0
        var lastStartedAt: Date?
        /// 在途那一次的號碼。nil ＝ 沒有在掃。
        var token: Int?
    }

    private var selected: Set<String> = []
    /// 最近一次讀成功的清單（之後讀失敗照用：沒讀到 ≠ 不在了）。
    public private(set) var hosts: RexHosts?
    public private(set) var listFailure: RexMiss?
    private var listStartedAt: Date?
    private var listInFlight = false
    private var states: [String: State] = [:]
    private var lastToken = 0

    /// 這台 Mac 的 `host_id`（本機掃描給的）。nil ＝ 還不知道。
    public var localHostId: String?

    public init() {}

    // MARK: - 勾選與清單

    /// - Parameter keys: `Preferences.tickedMachineKeys`。
    public mutating func select(_ keys: Set<String>) {
        selected = keys
        forgetUnwanted()
    }

    public func listDue(now: Date) -> Bool {
        guard !listInFlight else { return false }
        guard let started = listStartedAt else { return true }
        return now.timeIntervalSince(started) >= Self.listInterval
    }

    public mutating func listStarted(now: Date) {
        listStartedAt = now
        listInFlight = true
    }

    public mutating func listRead(_ r: Result<RexHosts, RexMiss>, now: Date) {
        listInFlight = false
        switch r {
        case .success(let new):
            hosts = new
            listFailure = nil
            forgetUnwanted()
        case .failure(let miss):
            listFailure = miss
        }
    }

    /// 勾了而且清單裡有的那幾台，照 `MachineCatalog` 的順序。
    private var wanted: [RexHostTarget] {
        MachineCatalog.merge(rex: hosts, herdr: []).compactMap { m in
            guard !m.isThisMac, selected.contains(m.key), let label = m.rexLabel,
                  let address = m.rexAddress,
                  RexCommand.remoteScanArguments(address: address) != nil else { return nil }
            return RexHostTarget(key: m.key, label: label, address: address)
        }
    }

    private mutating func forgetUnwanted() {
        let keys = Set(wanted.map(\.key))
        states = states.filter { keys.contains($0.key) }
    }

    // MARK: - 每一台

    /// 現在該掃的幾台：沒在掃、而且離上次**開始**掃過了一個間隔（10 秒，連續失敗退避到 60）。
    public func due(now: Date) -> [RexHostTarget] {
        wanted.filter { w in
            guard let s = states[w.key] else { return true }
            guard s.token == nil else { return false }
            guard let started = s.lastStartedAt else { return true }
            return now.timeIntervalSince(started) >= RemoteTracker.interval(failures: s.failures)
        }
    }

    /// - Returns: 這一次的號碼，回報結果時帶回來。
    public mutating func scanStarted(_ label: String, now: Date) -> Int {
        lastToken += 1
        var s = states[MachineCatalog.key(label: label)] ?? State()
        s.lastStartedAt = now
        s.token = lastToken
        states[MachineCatalog.key(label: label)] = s
        return lastToken
    }

    /// 號碼對不上（中途取消勾選過）就整個丟掉。
    public mutating func scanned(_ label: String, token: Int,
                                 _ r: Result<RexRemoteScan, RexMiss>, now: Date) {
        let key = MachineCatalog.key(label: label)
        guard var s = states[key], s.token == token else { return }
        s.token = nil
        switch r {
        case .success(let scan):
            s.sessions = scan.sessions
            s.hostId = scan.hostId
            if let id = scan.hostId { knownHostIds[key] = id }
            s.lastOkAt = now
            s.failure = nil
            s.failures = 0
        case .failure(let miss):
            s.failure = miss
            s.failures += 1
        }
        states[key] = s
    }

    /// 勾選的每一台，不併重複的。併不併、留哪一個讀數由 `MachineBoard` 決定。
    var readingsByKey: [String: RexHostReading] {
        Dictionary(wanted.map { w in
            let s = states[w.key]
            return (w.key, RexHostReading(key: w.key, label: w.label, sessions: s?.sessions,
                                          lastOkAt: s?.lastOkAt, failure: s?.failure))
        }, uniquingKeysWith: { first, _ in first })
    }

    /// key → 掃到過的 `host_id`。取消勾選之後仍記得（只在記憶體）。
    private(set) var knownHostIds: [String: String] = [:]

    /// 勾選的每一台（清單裡有的、連得了的），還沒掃過的也在裡面。
    ///
    /// ⚠️ 同一台只算一份：`host_id` 跟這台 Mac、或跟清單順序在前的某一台相同的不列。
    /// `host_id` 不知道的不併。
    public var readings: [RexHostReading] {
        var seen = Set([localHostId].compactMap { $0 })
        return wanted.compactMap { w in
            let s = states[w.key]
            if let id = s?.hostId, !seen.insert(id).inserted { return nil }
            return RexHostReading(key: w.key, label: w.label, sessions: s?.sessions,
                                  lastOkAt: s?.lastOkAt, failure: s?.failure)
        }
    }
}
