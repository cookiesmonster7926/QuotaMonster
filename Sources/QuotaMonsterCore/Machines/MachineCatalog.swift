import Foundation

/// 一個來源裡的一台（Rex 的一個主機、或 herdr 的一台機器）；第一筆固定是這台 Mac。
public struct MachineEntry: Equatable, Sendable {
    /// 偏好檔記的那個字：`rex:<host id>`、`herdr:<machine id>`，這台 Mac 固定是空字串。
    public let key: String
    /// 給人看的名字。nil 只會發生在這台 Mac、而且 Rex 沒回報。
    public let name: String?
    public let isThisMac: Bool
    public let rexHostId: String?
    /// Rex 的原樣標籤。nil ＝ Rex 不認得這台。
    public let rexLabel: String?
    public let herdrId: String?
    /// `-S` 要的 https 位址（`RexHosts.parse` 驗證過的）。nil ＝ 沒有、或 Rex 不認得這台。
    public let rexAddress: String?
    /// Rex 認得這台、但這一版連不了的原因（給人看）。nil ＝ 連得了、或跟 Rex 無關（這台、只在 herdr）。
    public let rexUnsupportedReason: String?
    /// 只有這台 Mac 有：併進它的同名來源的 key（它們不另外列，也不算「清單裡沒有」）。
    public let foldedKeys: [String]

    public init(key: String, name: String?, isThisMac: Bool,
                rexHostId: String?, rexLabel: String?, rexAddress: String? = nil,
                rexUnsupportedReason: String? = nil, herdrId: String?, foldedKeys: [String] = []) {
        self.foldedKeys = foldedKeys
        self.key = key
        self.name = name
        self.isThisMac = isThisMac
        self.rexHostId = rexHostId
        self.rexLabel = rexLabel
        self.rexAddress = rexAddress
        self.rexUnsupportedReason = rexUnsupportedReason
        self.herdrId = herdrId
    }
}

/// 把這台 Mac、Rex 的主機、herdr 的機器列成一份清單。
///
/// ⚠️ **勾選認來源的穩定 id，不認名字。** 名字會改、會重複、會被另一台拿去用，而清單裡有別人的
/// 共用機器：認名字的話，使用者沒勾的那台會被連到。所以這裡一個來源的一台就是一筆，位址與名字
/// 永遠出自同一筆；哪幾筆在畫面上併成一列是 `MachineBoard` 的事，不影響誰可以連。
///
/// 清單裡沒有的機器**不代表**不存在（可能只是還沒讀到），所以這裡不刪任何偏好。
public enum MachineCatalog {

    /// 這台 Mac 的 key。別台的 key 一定有前綴，不會跟它撞。
    public static let thisMacKey = ""

    static let rexPrefix = "rex:"
    public static let herdrPrefix = "herdr:"

    static let sshOnlyReason = "只能經 ssh 連線，這一版不支援"
    static let noHttpsReason = "沒有可用的 https 位址，這一版不支援"

    public static func rexKey(_ hostId: String) -> String { rexPrefix + hostId }
    public static func herdrKey(_ machineId: String) -> String { herdrPrefix + machineId }

    /// key 裡的來源 id。不是遠端的 key（這台、舊版記的名字）回 nil。
    static func sourceId(_ key: String) -> String? {
        [rexPrefix, herdrPrefix].first { key.hasPrefix($0) }.map { String(key.dropFirst($0.count)) }
    }

    /// 只拿來比兩個名字一不一樣（是不是這台、畫面上要不要併列）。**不當偏好的 key。**
    static func nameKey(_ name: String) -> String { name.lowercased() }

    /// - Returns: 這台永遠第一，其他照名字、再照來源與 id 排 —— 不跟著來源回傳的順序跳。
    public static func merge(rex: RexHosts?, herdr: [RemoteMachineInfo]) -> [MachineEntry] {
        let home = rex?.homeLabel.flatMap { HerdrOutput.clean($0, max: HerdrOutput.maxText) }
        let homeKey = home.map(nameKey)
        var others: [String: MachineEntry] = [:]
        var folded: [String] = []
        var macRexId: String?
        var macHerdrId: String?

        // 同一個 id 列了兩次：固定取有 https 的那一筆，不跟著清單順序換。
        let hosts = (rex?.hosts ?? []).compactMap { host -> (RexHost, String)? in
            // 沒有 id 就沒有可以記的東西，不列。
            guard !host.id.isEmpty,
                  let name = HerdrOutput.clean(host.label, max: HerdrOutput.maxText) else { return nil }
            return (host, name)
        }.sorted { a, b in
            (a.0.httpsAddress == nil ? 1 : 0, nameKey(a.1), a.0.httpsAddress ?? "")
                < (b.0.httpsAddress == nil ? 1 : 0, nameKey(b.1), b.0.httpsAddress ?? "")
        }
        for (host, name) in hosts {
            let key = rexKey(host.id)
            if nameKey(name) == homeKey {
                folded.append(key)
                macRexId = macRexId ?? host.id
            } else if others[key] == nil {
                let refusal = host.sshOnly ? sshOnlyReason : noHttpsReason
                others[key] = MachineEntry(
                    key: key, name: name, isThisMac: false,
                    rexHostId: host.id, rexLabel: host.label, rexAddress: host.httpsAddress,
                    rexUnsupportedReason: host.httpsAddress == nil ? refusal : nil, herdrId: nil)
            }
        }
        // 同一個 id 有一筆就是這台：整個 id 都不連。
        for key in folded { others[key] = nil }

        for machine in herdr {
            guard let name = HerdrOutput.clean(machine.label, max: HerdrOutput.maxText) else { continue }
            let key = herdrKey(machine.id)
            if nameKey(name) == homeKey {
                folded.append(key)
                macHerdrId = macHerdrId ?? machine.id
            } else if others[key] == nil {
                others[key] = MachineEntry(key: key, name: name, isThisMac: false,
                                           rexHostId: nil, rexLabel: nil, herdrId: machine.id)
            }
        }

        let thisMac = MachineEntry(key: thisMacKey, name: home, isThisMac: true,
                                   rexHostId: macRexId, rexLabel: rex?.homeLabel, herdrId: macHerdrId,
                                   foldedKeys: folded)
        return [thisMac] + others.values.sorted { a, b in
            (nameKey(a.name ?? ""), a.rexHostId == nil ? 1 : 0, a.key)
                < (nameKey(b.name ?? ""), b.rexHostId == nil ? 1 : 0, b.key)
        }
    }
}

extension Preferences {

    /// 這台要不要出現（面板與選單列同一個答案）。**預設只定義在這裡**（規矩 2）。
    public func showsMachine(_ m: MachineEntry) -> Bool {
        if m.isThisMac { return showsThisMac }
        if let explicit = shownMachines?[m.key] { return explicit }
        return remoteSessionsOn && m.herdrId != nil
    }

    /// 這台 Mac 的 session 要不要列、要不要計數、要不要通知。額度不受它影響。
    public var showsThisMac: Bool { shownMachines?[MachineCatalog.thisMacKey] ?? true }

    /// 明確取消勾選的 —— herdr 不讀、不畫它們。
    public var hiddenMachineKeys: Set<String> {
        Set((shownMachines ?? [:]).filter { !$0.value }.keys)
    }

    /// 要不要用 `rex -S` 去連它。⚠️ **只有明確勾過、而且有 https 位址的**：因為舊行為而看得到的
    /// herdr 機器不算 —— 使用者同意的是 herdr 去連，不是 Rex。
    public func scansRex(_ m: MachineEntry) -> Bool {
        !m.isThisMac && m.rexAddress != nil && tickedMachineKeys.contains(m.key)
    }

    /// 明確勾了的遠端機器（含這次清單沒看到的）。
    /// 沒有來源前綴的 key（以名字記的）對不上任何一台，當沒勾。
    public var tickedMachineKeys: Set<String> {
        Set((shownMachines ?? [:]).filter { $0.value && MachineCatalog.sourceId($0.key) != nil }.keys)
    }

    /// - Parameter name: 勾或取消的當下那台叫什麼。只拿來顯示；nil ＝ 保留原本記的。
    public mutating func setMachine(_ key: String, shown: Bool, name: String? = nil) {
        var map = shownMachines ?? [:]
        // 這台的預設就是顯示，勾回去等於沒調過。
        map[key] = key == MachineCatalog.thisMacKey && shown ? nil : shown
        shownMachines = map.isEmpty ? nil : map
        if key != MachineCatalog.thisMacKey, let name {
            machineNames = (machineNames ?? [:]).merging([key: name]) { _, new in new }
        }
    }
}
