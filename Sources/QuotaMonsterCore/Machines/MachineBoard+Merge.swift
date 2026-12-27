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

        // 同一個 `host_id`（清單給的、或掃到過的）併成一組。
        var groups: [(entries: [MachineEntry], ids: Set<String>)] = []
        for entry in entries where !entry.isThisMac {
            let ids = Set([entry.rexHostId, rex?.knownHostIds[entry.key]].compactMap { $0 })
            if let i = groups.firstIndex(where: { !$0.ids.isDisjoint(with: ids) }) {
                groups[i].entries.append(entry)
                groups[i].ids.formUnion(ids)
            } else {
                groups.append(([entry], ids))
            }
        }
        // 就是這台 Mac 的另一個登記：本機已經算過了。
        if let mine = rex?.localHostId { groups.removeAll { $0.ids.contains(mine) } }

        let macShown = preferences.showsThisMac
        var choices = entries.filter(\.isThisMac).map { mac in
            MachineChoice(id: mac.key, keys: [mac.key], name: mac.name, isThisMac: true,
                          isShown: macShown, source: nil, state: .local,
                          counts: macShown ? local : nil)
        }
        var rows: [RemoteSessionRow] = []
        var offline: [MachineNotice] = []
        var ordinals: [String: Int] = [:]
        let readings = rex?.readingsByKey ?? [:]

        for group in groups {
            let keys = group.entries.map(\.key)
            let lead = group.entries.first { $0.rexAddress != nil } ?? group.entries[0]
            let name = lead.name ?? lead.key
            let explicit = keys.compactMap { preferences.shownMachines?[$0] }
            // 勾任一筆等於勾這台。
            let shown = explicit.contains(true)
                || (!explicit.contains(false) && group.entries.contains { preferences.showsMachine($0) })

            var source: MachineSource?
            var state = MachineState.off
            var found: (sessions: [RemoteSession], at: Date)?

            if !group.entries.contains(where: { $0.rexAddress != nil || $0.herdrId != nil }) {
                state = .unsupported(lead.rexUnsupportedReason ?? MachineCatalog.noHttpsReason)
            } else if shown {
                let viaRex = keys.compactMap { readings[$0] }
                let viaHerdr = herdrMachines.filter { keys.contains(MachineCatalog.key(label: $0.info.label)) }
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
                        let why = herdrDown ? nil : viaHerdr.first {
                            MachineCatalog.key(label: $0.info.label) == lead.key
                        }?.failure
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
            choices.append(MachineChoice(id: lead.key, keys: keys, name: name, isThisMac: false,
                                         isShown: shown, source: source, state: state, counts: counts))
        }
        // ── 勾了、但沒有任何清單講得出它在哪 ──
        // 這台 Mac 的名字不算（它併在第一筆裡）。
        let home = rex?.hosts?.homeLabel.map { MachineCatalog.key(label: $0) }
        let known = Set(entries.map(\.key) + [home].compactMap { $0 })
        let gone: MachineState
        if let herdr, herdr.listState == nil {
            gone = .loading                       // herdr 的清單還沒讀完，可能在那裡
        } else if !preferences.rexStatusOn {
            gone = .noList("Rex 狀態讀取關著")
        } else if rex?.hosts != nil {
            gone = .notListed
        } else if let miss = rex?.listFailure {
            gone = .noList(Self.listCaption(miss))
        } else {
            gone = .loading                       // 第一次還沒讀完
        }
        let missing = preferences.tickedMachineKeys.subtracting(known).sorted().map { key in
            MachineChoice(id: key, keys: [key], name: key, isThisMac: false, isShown: true,
                          source: nil, state: gone, counts: nil)
        }
        switch gone {
        case .notListed:
            offline += missing.map {
                MachineNotice(id: $0.id, name: $0.id, state: gone, caption: "清單裡沒有")
            }
        case .noList(let why) where !missing.isEmpty:
            let one = missing.count == 1
            offline.append(MachineNotice(id: one ? missing[0].id : "rex-list",
                                         name: one ? missing[0].id : "\(missing.count) 台電腦",
                                         state: gone, caption: why))
        default:
            break
        }

        self.choices = choices
        self.missing = missing
        self.sessions = rows
        self.offline = offline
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
