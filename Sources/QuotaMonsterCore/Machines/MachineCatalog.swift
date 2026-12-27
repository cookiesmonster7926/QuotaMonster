import Foundation

/// 「顯示哪幾台」清單上的一台。
public struct MachineEntry: Equatable, Sendable {
    /// 偏好檔記的那個字（小寫的名字）。這台 Mac 固定是空字串。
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

    public init(key: String, name: String?, isThisMac: Bool,
                rexHostId: String?, rexLabel: String?, rexAddress: String? = nil,
                rexUnsupportedReason: String? = nil, herdrId: String?) {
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

/// 把這台 Mac、Rex 的主機、herdr 的機器合成一份清單。
///
/// 名字不分大小寫相同就是同一台。清單裡沒有的機器**不代表**不存在（可能只是還沒讀到），
/// 所以這裡不刪任何偏好。
public enum MachineCatalog {

    /// 這台 Mac 的 key。`clean` 不會回空字串，不會跟別台撞。
    public static let thisMacKey = ""

    static let sshOnlyReason = "只能經 ssh 連線，這一版不支援"
    static let noHttpsReason = "沒有可用的 https 位址，這一版不支援"

    public static func key(label: String) -> String {
        (HerdrOutput.clean(label, max: HerdrOutput.maxText) ?? label).lowercased()
    }

    /// - Returns: 這台永遠第一，其他照 key 排 —— 不跟著來源回傳的順序跳。
    public static func merge(rex: RexHosts?, herdr: [RemoteMachineInfo]) -> [MachineEntry] {
        let home = rex?.homeLabel.flatMap { HerdrOutput.clean($0, max: HerdrOutput.maxText) }
        let homeKey = home?.lowercased()
        var thisMac = MachineEntry(key: thisMacKey, name: home, isThisMac: true,
                                   rexHostId: nil, rexLabel: rex?.homeLabel, herdrId: nil)
        var others: [String: MachineEntry] = [:]

        /// 同一個來源有兩台同名時，留第一個 id（它們共用同一格勾選）。
        func add(label: String, rexHost: RexHost? = nil, herdrId: String? = nil) {
            guard let name = HerdrOutput.clean(label, max: HerdrOutput.maxText) else { return }
            let isThisMac = name.lowercased() == homeKey
            let old = isThisMac ? thisMac : others[name.lowercased()]
            let address = old?.rexAddress ?? rexHost?.httpsAddress
            let refusal = rexHost.map { $0.sshOnly ? sshOnlyReason : noHttpsReason }
            let merged = MachineEntry(
                key: isThisMac ? thisMacKey : name.lowercased(),
                name: old?.name ?? name,
                isThisMac: isThisMac,
                rexHostId: old?.rexHostId ?? rexHost?.id,
                rexLabel: old?.rexLabel ?? rexHost?.label,
                rexAddress: address,
                rexUnsupportedReason: isThisMac || address != nil ? nil : old?.rexUnsupportedReason ?? refusal,
                herdrId: old?.herdrId ?? herdrId)
            if isThisMac { thisMac = merged } else { others[merged.key] = merged }
        }
        for host in rex?.hosts ?? [] { add(label: host.label, rexHost: host) }
        for machine in herdr { add(label: machine.label, herdrId: machine.id) }

        return [thisMac] + others.keys.sorted().compactMap { others[$0] }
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
    public var tickedMachineKeys: Set<String> {
        Set((shownMachines ?? [:]).filter { $0.value && $0.key != MachineCatalog.thisMacKey }.keys)
    }

    public mutating func setMachine(_ key: String, shown: Bool) {
        var map = shownMachines ?? [:]
        // 這台的預設就是顯示，勾回去等於沒調過。
        map[key] = key == MachineCatalog.thisMacKey && shown ? nil : shown
        shownMachines = map.isEmpty ? nil : map
    }
}
