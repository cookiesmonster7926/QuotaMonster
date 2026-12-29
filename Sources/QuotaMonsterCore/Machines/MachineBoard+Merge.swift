import Foundation

/// 合併本身：偏好、Rex 主機、herdr 機器 → 一份 `MachineBoard`。
extension MachineBoard {

    /// - Parameter local: 這台 Mac 的 session 計數（沒勾的話這裡自己丟掉）。
    public init(preferences: Preferences, rex: RexHostsTracker?, herdr: RemoteTracker?,
                local: MachineCounts, now: Date) {
        // 沒裝 herdr：它的舊資料整個不算。server 沒在跑：舊的列不是現在的。
        var herdrMachines = herdr?.machines ?? []
        var herdrDown = false
        switch herdr?.listState {
        case .failure(.notInstalled): herdrMachines = []
        case .failure(.serverNotRunning): herdrDown = true
        default: break
        }
        let entries = MachineCatalog.merge(rex: rex?.hosts, herdr: herdrMachines.map(\.info))
        let groups = Self.groups(entries, rex: rex)
        let names = Self.distinct(groups.map { Self.lead($0) }.map { ($0.name ?? $0.key, $0.key) })

        let macShown = preferences.showsThisMac
        var choices = entries.filter(\.isThisMac).map { mac in
            MachineChoice(id: mac.key, keys: [mac.key], keyNames: [:], name: mac.name, isThisMac: true,
                          isShown: macShown, source: nil, state: .local,
                          counts: macShown ? local : nil)
        }
        var rows: [RemoteSessionRow] = []
        var offline: [MachineNotice] = []
        var ordinals: [String: Int] = [:]
        let readings = rex?.readingsByKey ?? [:]

        for (group, name) in zip(groups, names) {
            let keys = group.map(\.key)
            let lead = Self.lead(group)
            // 每個來源各看各的同意；只讀同意了的那幾條。有任何一條就算勾著。
            let consented = group.filter(preferences.showsMachine)
            let shown = !consented.isEmpty
            // 只看得到同意了的那幾條裡有沒有路可走；沒勾的看整列。
            let paths = shown ? consented : group
            let refusal = paths.compactMap(\.rexUnsupportedReason).first ?? MachineCatalog.noHttpsReason

            var source: MachineSource?
            var state = MachineState.off
            var found: (sessions: [RemoteSession], at: Date)?

            if !paths.contains(where: { $0.rexAddress != nil || $0.herdrId != nil }) {
                state = .unsupported(refusal)
                // 勾著卻連不了：說得出原因，不可以整台沒聲沒息。
                if shown {
                    offline.append(MachineNotice(id: lead.key, name: name, state: state, caption: refusal))
                }
            } else if shown {
                let viaRex = consented.compactMap { readings[$0.key] }
                let herdrIds = Set(consented.compactMap(\.herdrId))
                let viaHerdr = herdrMachines.filter { herdrIds.contains($0.info.id) }
                let rexOk = viaRex.compactMap { r -> (sessions: [RemoteSession], at: Date)? in
                    guard r.failure == nil, let s = r.sessions, let at = r.lastOkAt else { return nil }
                    return (s, at)
                }.max { $0.at < $1.at }
                let herdrOk = herdrDown ? nil : viaHerdr.compactMap { m -> (sessions: [RemoteSession], at: Date)? in
                    guard m.failure == nil, let s = m.rows, let at = m.lastOkAt else { return nil }
                    return (s, at)
                }.max { $0.at < $1.at }

                // Rex 最近一次讀成功就只用它，否則 herdr —— 不相加。
                if let ok = rexOk {
                    (source, found, state) = (.rex, ok, .ok(lastReadAt: ok.at))
                } else if let ok = herdrOk {
                    (source, found, state) = (.herdr, ok, .ok(lastReadAt: ok.at))
                } else {
                    source = !viaRex.isEmpty ? .rex : (viaHerdr.isEmpty ? nil : .herdr)
                    let failed = viaRex.contains { $0.failure != nil }
                        || viaHerdr.contains { herdrDown || $0.failure != nil }
                    let seen = (viaRex.compactMap(\.lastOkAt) + viaHerdr.compactMap(\.lastOkAt)).max()
                    if !failed {
                        state = .loading
                    } else if let seen {
                        state = .unreachable(lastSeenAt: seen)
                        offline.append(MachineNotice(
                            id: lead.key, name: name, state: state,
                            caption: "連不上 · \(RemoteWords.ago(now.timeIntervalSince(seen)))最後看到"))
                    } else {
                        state = .neverRead
                        // herdr 那邊說得出是逾時還是讀不懂；它整個沒在跑的那一句另外有一行。
                        let why = herdrDown ? nil : viaHerdr.compactMap(\.failure).first
                        offline.append(MachineNotice(
                            id: lead.key, name: name, state: state,
                            caption: "還沒讀到 · \(why.map(RemoteWords.reason) ?? "連不上")"))
                    }
                }
            }

            var counts: MachineCounts?
            if let found, let source {
                let mine = found.sessions.map { s -> RemoteSessionRow in
                    // id 不含狀態（面板開著時列不可以因為狀態變了就換位置）；
                    // 開頭的符號是終端機標題的轉圈圈，也不含。
                    let stem = String((s.title ?? s.project ?? "").drop { !$0.isLetter && !$0.isNumber })
                    let base = "remote|\(lead.key)|\(stem)"
                    ordinals[base, default: 0] += 1
                    return RemoteSessionRow(id: "\(base)|\(ordinals[base] ?? 0)", machineKey: lead.key,
                                            machineName: name, source: source, title: s.title,
                                            project: s.project, status: s.status, lastReadAt: found.at)
                }
                rows += mine
                counts = MachineCounts(mine)
            }
            choices.append(MachineChoice(id: lead.key, keys: keys, keyNames: Self.keyNames(group),
                                         name: name, isThisMac: false, isShown: shown,
                                         source: source, state: state, counts: counts))
        }

        // ── 勾了、但沒有任何清單講得出它在哪 ──
        // 併進這台 Mac 的那幾個不算。Rex 的與 herdr 的各看自己的清單。
        let known = Set(entries.map(\.key) + entries.flatMap(\.foldedKeys))
        let rexGone: MachineState
        if !preferences.rexStatusOn {
            rexGone = .noList("Rex 狀態讀取關著")
        } else if rex?.hosts != nil {
            rexGone = .notListed
        } else if let miss = rex?.listFailure {
            rexGone = .noList(Self.listCaption(miss))
        } else {
            rexGone = .loading                    // 第一次還沒讀完
        }
        let herdrGone = Self.herdrGone(herdr)
        let lost = preferences.tickedMachineKeys.subtracting(known).sorted().compactMap {
            key -> (key: String, state: MachineState, recorded: String?)? in
            let state = key.hasPrefix(MachineCatalog.herdrPrefix) ? herdrGone : rexGone
            return state.map { (key, $0, preferences.machineNames?[key]) }
        }
        // 跟清單上的某一台同名時帶 id 碼，看得出不是那一台。
        let lostNames = Self.distinct(
            lost.map { ($0.recorded ?? MachineCatalog.sourceId($0.key) ?? $0.key, $0.key) },
            taken: names)
        let missing = zip(lost, lostNames).map { item, name in
            MachineChoice(id: item.key, keys: [item.key],
                          keyNames: item.recorded.map { [item.key: $0] } ?? [:],
                          name: name, isThisMac: false, isShown: true,
                          source: nil, state: item.state, counts: nil)
        }
        offline += missing.filter { $0.state == .notListed }.map {
            MachineNotice(id: $0.id, name: $0.name ?? $0.id, state: .notListed, caption: "清單裡沒有")
        }
        // 清單讀不到的原因是同一個，合成一行。
        let unread = missing.filter { if case .noList = $0.state { true } else { false } }
        if let first = unread.first, case .noList(let why) = first.state {
            let one = unread.count == 1
            offline.append(MachineNotice(id: one ? first.id : "rex-list",
                                         name: one ? first.name ?? first.id : "\(unread.count) 台電腦",
                                         state: first.state, caption: why))
        }

        self.choices = choices
        self.missing = missing
        self.sessions = rows
        self.offline = offline
    }

    /// 畫面上哪幾筆併成一列。**只影響怎麼畫**，不影響哪一條路可以連。
    ///
    /// - Rex 的：`host_id`（清單給的、或掃到過的）相同的併在一起
    /// - herdr 的：跟某一列 Rex 的同名（不分大小寫），而且兩邊都只有一台叫這個名字才併
    private static func groups(_ entries: [MachineEntry], rex: RexHostsTracker?) -> [[MachineEntry]] {
        var rexGroups: [(entries: [MachineEntry], ids: Set<String>)] = []
        for entry in entries where !entry.isThisMac && entry.rexHostId != nil {
            let ids = Set([entry.rexHostId, rex?.knownHostIds[entry.key]].compactMap { $0 })
            if let i = rexGroups.firstIndex(where: { !$0.ids.isDisjoint(with: ids) }) {
                rexGroups[i].entries.append(entry)
                rexGroups[i].ids.formUnion(ids)
            } else {
                rexGroups.append(([entry], ids))
            }
        }
        var groups = rexGroups.map(\.entries)
        func named(_ entry: MachineEntry) -> String { MachineCatalog.nameKey(entry.name ?? "") }
        let herdr = entries.filter { !$0.isThisMac && $0.herdrId != nil }
        for entry in herdr {
            let twins = herdr.filter { named($0) == named(entry) }.count
            let matches = rexGroups.indices.filter { i in
                rexGroups[i].entries.contains { named($0) == named(entry) }
            }
            if twins == 1, matches.count == 1 {
                groups[matches[0]].append(entry)
            } else {
                groups.append([entry])
            }
        }
        // 就是這台 Mac 的另一個登記：本機已經算過了。
        if let mine = rex?.localHostId {
            let aliases = rexGroups.indices.filter { rexGroups[$0].ids.contains(mine) }
            for i in aliases.reversed() { groups.remove(at: i) }
        }
        return groups.sorted {
            let a = lead($0), b = lead($1)
            return (MachineCatalog.nameKey(a.name ?? ""), a.key) < (MachineCatalog.nameKey(b.name ?? ""), b.key)
        }
    }

    /// 代表那一列的那一筆（名字、列的 id 都用它的）。跟目前讀哪一條路無關。
    private static func lead(_ group: [MachineEntry]) -> MachineEntry {
        group.first { $0.rexAddress != nil } ?? group[0]
    }

    private static func keyNames(_ group: [MachineEntry]) -> [String: String] {
        Dictionary(group.compactMap { e in e.name.map { (e.key, $0) } }, uniquingKeysWith: { a, _ in a })
    }

    /// 同名（不分大小寫）的幾個在名字後面加 id 末 4 碼；末 4 碼也撞就寫整個 id，再撞寫整個 key。
    /// - Parameter taken: 已經在畫面上的名字，跟它們同名也要加。
    private static func distinct(_ items: [(name: String, key: String)],
                                 taken: [String] = []) -> [String] {
        items.map { item in
            let name = MachineCatalog.nameKey(item.name)
            let twins = items.filter { MachineCatalog.nameKey($0.name) == name && $0.key != item.key }
            guard !twins.isEmpty || taken.contains(where: { MachineCatalog.nameKey($0) == name }) else {
                return item.name
            }
            let tails: [(String) -> String] = [
                { String((MachineCatalog.sourceId($0) ?? $0).suffix(4)) },
                { MachineCatalog.sourceId($0) ?? $0 },
                { $0 },
            ]
            let tail = tails.first { tail in !twins.contains { tail($0.key) == tail(item.key) } } ?? tails[2]
            let shown = HerdrOutput.clean(tail(item.key), max: HerdrOutput.maxText) ?? item.key
            return "\(item.name)（\(shown)）"
        }
    }

    /// herdr 那邊勾過、清單上看不到的是什麼狀況。nil ＝ 不下結論也不列：herdr 沒開、沒裝，
    /// 或清單一次都沒讀成功（原因 `RemoteTracker.view` 另外有一行）。
    private static func herdrGone(_ herdr: RemoteTracker?) -> MachineState? {
        guard let herdr else { return nil }
        if herdr.listState == nil { return .loading }
        if case .failure(.notInstalled) = herdr.listState { return nil }
        return herdr.listEverRead ? .notListed : nil
    }

    /// 電腦清單讀不到時的那一句。沒裝 Rex 是另一回事，分開講。
    private static func listCaption(_ miss: RexMiss) -> String {
        let head = "讀不到 Rex 的電腦清單"
        switch miss {
        case .notInstalled: return "沒裝 Rex"
        case .timedOut:     return head + " · 逾時"
        case .unreadable:   return head + " · 回應讀不懂"
        case .launchFailed: return head + " · 執行不了 rex"
        case .failed:       return head
        }
    }
}

extension GlyphState {
    /// 加上別台電腦正在等你的 session。
    public func adding(blockedSessions extra: Int) -> GlyphState {
        guard extra > 0 else { return self }
        return GlyphState(fiveHourRemaining: fiveHourRemaining, sevenDayRemaining: sevenDayRemaining,
                          runningAgents: runningAgents, blockedSessions: blockedSessions + extra,
                          exhausted: exhausted, freshness: freshness, finishGlow: finishGlow,
                          quotaThresholds: quotaThresholds, gaugeWindows: gaugeWindows)
    }
}
