import Foundation
import QuotaMonsterCore

/// `QuotaMonsterApp --dump`：把 Core 從真實資料讀到的東西印出來。
///
/// 這裡**沒有任何新邏輯** —— 只是把已經測過的函式接到 stdout，
/// 用來確認資料層在真實機器上的行為與 fixture 一致。
enum Dump {
    static func run() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let now = Date()

        print("QuotaMonster — 資料層真實資料驗證")
        print(String(repeating: "─", count: 58))

        // ── 額度來源一：~/.claude.json ──────────────────────────
        let claudeJSON = home.appendingPathComponent(".claude.json")
        var fromClaudeJSON: UsageSnapshot?
        do {
            fromClaudeJSON = try ClaudeJSONUsageReader().read(claudeJSON, now: now,
                                                              expectedAccount: nil)
            if let snap = fromClaudeJSON {
                let age = Int(now.timeIntervalSince(snap.fetchedAt))
                print("來源 A  ~/.claude.json · cachedUsageUtilization")
                print("        抓取於 \(age) 秒前（\(age / 60) 分鐘）  →  \(describe(snap.freshness))")
                print("        5 小時  \(describe(snap.fiveHour, now: now))")
                print("        7 天    \(describe(snap.sevenDay, now: now))")
                for (k, w) in snap.perModel.sorted(by: { $0.key < $1.key }) {
                    print("        \(k)  \(describe(w, now: now))")
                }
            } else {
                print("來源 A  ~/.claude.json 沒有快取，或帳號不符")
            }
        } catch {
            print("來源 A  讀取失敗：\(error)")
        }

        // ── 額度來源二：statusline tee ──────────────────────────
        print(String(repeating: "·", count: 58))
        let cacheDir = StatusLineCacheReader.defaultDirectory(home: home)
        let payloads = StatusLineCacheReader().read(directory: cacheDir, now: now)
        if payloads.isEmpty {
            print("來源 B  statusline tee 快取是空的")
            print("        \(cacheDir.path)")
            print("        沒裝 tee，或狀態列還沒重新渲染過。"
                  + "安裝：bash scripts/install_statusline_tee.sh --apply")
        } else {
            print("來源 B  statusline tee · \(payloads.count) 個 session 的 payload")
            print("        \(cacheDir.path)")
            for p in payloads.sorted(by: { $0.capturedAt > $1.capturedAt }) {
                let age = Int(now.timeIntervalSince(p.capturedAt))
                let id = p.sessionId.map { String($0.prefix(8)) } ?? "(無 session_id)"
                print("        \(id)  \(age) 秒前  \(describeContext(p))")
                print("                  5 小時 \(describe(p.fiveHour, now: now))")
                print("                  7 天   \(describe(p.sevenDay, now: now))")
                if let s = p.spendLimit {
                    print("                  spend  \(describe(s, now: now))")
                }
            }
        }

        // ── 帳號與 session 歸屬 ─────────────────────────────────
        // 活著的 session 與來源在這裡就要知道：狀態列的數字歸給哪個帳號靠它們。
        let dir = home.appendingPathComponent(".claude/sessions")
        let raw = SessionRegistryReader().read(directory: dir)
        let live = SessionStateResolver().resolve(raw)
        // 來源：與 app 同一條 —— `RexMonitor.scan` → `SessionOriginTracker` → 行程鏈證據。
        // 畫的是使用者的偏好：關掉的話跟 app 一樣一次都不執行 rex。
        let preferences = Preferences.load(Preferences.defaultURL(home: home)) ?? .empty
        let rex = rexOutcome(preferences: preferences) {
            RexMonitor.executable(home: home).map { RexMonitor.scan($0, home: home) }
                ?? .missed(.notInstalled)
        }
        var origins = SessionOriginTracker()
        if let rex { origins.scanned(rex, pids: live.map(\.session.pid)) }
        let placements = origins.placements(for: live) {
            SessionActivator.hostEvidence(pid: $0.pid, entrypoint: $0.entrypoint)
        }
        // ── 電腦 ───────────────────────────────────────────────
        // 遠端的狀態與計數只有執行中的 app 有：這裡不連任何一台。
        let hosts = hostList(preferences: preferences) {
            RexMonitor.executable(home: home).flatMap {
                try? RexHosts.read(RexMonitor.runBlocking($0, RexCommand.hostsArguments, home: home,
                                                          timeout: RexCommand.timeout)).get()
            }
        }
        print(String(repeating: "·", count: 58))
        print("電腦    顯示哪幾台（遠端不連，狀態與計數以執行中的 app 為準）")
        for line in machineLines(preferences: preferences, hosts: hosts,
                                 local: MachineCounts(SessionSummary(live))) {
            print("        \(line)")
        }
        if preferences.rexStatusOn, hosts == nil { print("        （讀不到 Rex 的主機清單）") }

        // 與 app 同一支。⚠️ 沒有報表：問報表要執行 `claude`，診斷不執行。
        var accountResolver = SessionAccountResolver()
        let (board, sessionAccounts) = DataStore.accountState(
            accounts: UsageReportMonitor.accounts(home: home), sessions: live,
            origin: { placements[$0.sessionId]?.origin ?? .unknown }, resolver: &accountResolver,
            statusLine: payloads, witnessed: [:], claudeJSON: fromClaudeJSON,
            reports: UsageReportTracker(), nicknames: preferences.accountNicknames ?? [:], now: now)

        // ── 最後採用哪一個 ──────────────────────────────────────
        print(String(repeating: "·", count: 58))
        print("帳號    \(board.accounts.count) 個（額度報表只有執行中的 app 會問，"
              + "所以這裡沒有分模型列）")
        for line in accountLines(board, now: now) { print("        \(line)") }
        print(String(repeating: "·", count: 58))
        // 歷史、每日圖、預測記的那一個（預設帳號）。
        let history = board.historyAccount
        let historyUsage = history?.snapshot
        if let history, let picked = historyUsage {
            let label = history.snapshotSource == .claudeJSON ? "~/.claude.json（來源 A）"
                                                              : "statusline tee（來源 B）"
            let age = Int(now.timeIntervalSince(picked.fetchedAt))
            // 不可以無條件寫「因為它比較新」。statusline 的 payload 存在但都沒帶
            // 額度窗口時，選中的是 16 小時前的 ~/.claude.json —— 那句話會變成
            // 在一份「1 秒前」的 payload 底下宣稱 57600 秒前的東西比較新。
            let usable = payloads.filter(\.hasAnyWindow).count
            let reason: String
            if history.snapshotSource == .statusLine {
                reason = "它比較新（\(age) 秒前）"
            } else if payloads.isEmpty {
                reason = "沒有 statusline 快取可用"
            } else if usable == 0 {
                reason = "\(payloads.count) 份 statusline payload 都沒有帶額度窗口"
            } else {
                reason = "它比較新（\(age) 秒前）"
            }
            print("採用    \(history.name) 的 \(label)，因為\(reason)")
            let noFiveHour = picked.hasNoFiveHourWindow
            print("        5 小時  " + (noFiveHour
                  ? "—（看起來這個帳號沒有 5 小時窗口：有新讀數的 session 都沒有它）"
                  : describe(picked.fiveHour, now: now)))
            print("        7 天    \(describe(picked.sevenDay, now: now))")
            print("        新鮮度  \(describe(picked.freshness))")
            // 依據的條件本身在 `UsageSourceSelector`（Core），這裡只是照著講。
            print("        hasNoFiveHourWindow = \(noFiveHour)  ← "
                  + (noFiveHour
                     ? "挑中的讀數有錨點或見證且沒過期，剩下的 payload 與 ~/.claude.json 都沒提過 five_hour"
                     : picked.fiveHour != nil
                       ? "有 5 小時的讀數"
                       : "沒有 5 小時讀數，但條件不齊，不能斷定沒有這個窗口"))
            print("        （這是一次性的讀取，沒有「看到數字在變」的證據，新鮮度可能比 app 裡保守）")
            print()
            print(noFiveHour
                  ? "        ↑ 7 天這個數字必須與你狀態列上的 7d 相同。不同就是有 bug。"
                  : "        ↑ 這兩個數字必須與你狀態列上的 5h/7d 相同。不同就是有 bug。")
        } else if history == nil {
            print("採用    沒有預設帳號 —— 不記歷史、不畫用量圖、不預測")
        } else {
            print("採用    兩個來源都沒有可用讀數 —— 面板會顯示「—」而不是 0%")
        }

        // ── 分模型（面板用額度報表的；這裡不執行 claude，只看得到舊快取）──
        print(String(repeating: "·", count: 58))
        if let b = try? ClaudeJSONUsageReader().readScoped(claudeJSON, now: now), !b.scoped.isEmpty {
            let age = Int(b.age(now: now))
            print("分模型  來自 ~/.claude.json 的 limits 陣列（\(age / 60) 分鐘前）")
            for e in b.scoped.sorted(by: { $0.percent > $1.percent }) {
                print("        \(e.modelName.padded(12)) \(describe(UsageWindow(percent: e.percent, resetsAt: e.resetsAt), now: now))")
            }
            print("        ↑ 面板不用這一份：它的分模型列來自額度報表，--dump 不執行 claude 所以沒有。")
        } else {
            print("分模型  ~/.claude.json 沒有 limits 項目")
        }

        // ── 時間序列 ────────────────────────────────────────────
        print(String(repeating: "·", count: 58))
        let historyFile = UsageHistory.defaultURL(home: home)
        let samples = UsageHistory().read(historyFile, now: now)
        if samples.isEmpty {
            print("歷史    還沒有取樣點：\(historyFile.path)")
        } else {
            let span = now.timeIntervalSince(samples[0].at)
            print("歷史    \(samples.count) 個取樣點，最早的在 \(Int(span / 3600)) 小時前")
            print("        \(historyFile.path)")
            for s in samples.suffix(3) {
                let ago = Int(now.timeIntervalSince(s.at))
                print("        \(ago) 秒前  5h=\(s.fiveHour.map(String.init) ?? "—")  "
                      + "7d=\(s.sevenDay.map(String.init) ?? "—")")
            }
            if span < 2 * 86400 {
                print("        （每日長條圖要約兩天的資料才有意義）")
            }
        }

        // ── 展望 ───────────────────────────────────────────────
        //
        // 這一段存在的理由跟拒絕要具名是同一個：面板上「沒有箭頭」
        // 與「沒有投射」看起來都是一片安靜，只有這裡說得出為什麼。
        print(String(repeating: "·", count: 58))
        if let u = historyUsage {
            let five = UsageOutlook.fiveHour(u.fiveHour, freshness: u.freshness,
                                             measuredAt: u.fetchedAt, now: now,
                                             samples: samples)
            let seven = UsageOutlook.sevenDay(u.sevenDay, freshness: u.freshness,
                                              measuredAt: u.fetchedAt)
            // 面板畫哪幾欄與這裡問同一支（`QuotaColumn.totals`）。
            let columns = QuotaColumn.totals(for: u)
            print("展望    5 小時  \(columns.contains(.fiveHour) ? outlookLine(five) : "—（面板不畫這一欄）")")
            print("        7 天    \(outlookLine(seven))")
            if let five {
                print("        ↑ 面板 5 小時那一欄的註腳就是這一句的短版。")
                print("        \(OutlookCaption.evidence(five))")
            }
        } else {
            print("展望    沒有可信讀數，什麼都不投射")
        }

        // ── session ────────────────────────────────────────────
        print(String(repeating: "─", count: 58))
        let summary = SessionSummary(live)
        print("Session  註冊表 \(raw.count) 筆 → 存活 \(summary.total) 筆"
              + "（\(raw.count - summary.total) 筆是殭屍，已被 pid+啟動時間比對濾掉）")
        let projectsForTitles = home.appendingPathComponent(".claude/projects")
        let resolverForTitles = SessionDirectoryResolver()
        print("         \(summary.blocked) 個在等你 · \(summary.working) 個工作中 · \(summary.idle) 個閒置")
        // ⚠️ 與面板同一套判準（`SessionTitle`）。診斷若顯示 `rl-1b` 而面板顯示
        // `0922作業`，使用者會以為兩邊看的不是同一個 session —— 規矩 28。
        func rawTitle(_ session: ClaudeSession) -> String {
            let fallback = session.name ?? String(session.sessionId.prefix(8))
            guard SessionTitle.isPlaceholder(session.nameSource) else { return fallback }
            let title = resolverForTitles.transcript(sessionId: session.sessionId,
                                                     projectsRoot: projectsForTitles)
                .flatMap { SessionTitle.aiTitle(inTranscript: $0) }
            return title ?? fallback
        }
        // ⚠️ 同名要接上唯一鍵，而且**必須與面板同一套判準** ——
        // 診斷顯示兩個「修t2」而面板顯示「修t2 · usage-ff」，
        // 使用者會以為兩邊看的不是同一批東西（規矩 28）。
        let shown = SessionTitle.disambiguate(live.map {
            SessionTitle.Titled(id: $0.session.sessionId,
                                title: rawTitle($0.session),
                                uniqueKey: $0.session.name)
        })
        func shownName(_ session: ClaudeSession) -> String {
            shown[session.sessionId] ?? rawTitle(session)
        }

        // 回覆第一行的標記：與 app 同一支（`TranscriptLedger` → `ReplyHeadline`）。
        // ⚠️ 只印種類，不印文字 —— 那是回覆內容。
        var ledger = TranscriptLedger()
        let transcriptFiles = Dictionary(live.compactMap { s in
            resolverForTitles.transcript(sessionId: s.session.sessionId,
                                         projectsRoot: projectsForTitles)
                .map { (s.session.sessionId, $0) }
        }, uniquingKeysWith: { first, _ in first })
        _ = ledger.closeTick(completion: transcriptFiles)
        let headlines = transcriptFiles.compactMapValues { ledger.headline(of: $0) }
        var headlineCounts: [String: Int] = [:]
        var hidden = 0

        for s in live {
            let mark = s.needsHuman ? "⏸" : (s.isWorking ? "▶" : "·")
            let reason = s.waitingFor.map { "  ← \($0.rawValue)" } ?? ""
            let name = shownName(s.session)
            let placement = placements[s.session.sessionId]
            let pane = placement?.rexPane.map { " · \(describe($0.state))" } ?? ""
            let headline = headlines[s.session.sessionId]
            let kind = describe(headline?.kind)
            headlineCounts[kind, default: 0] += 1
            // 這裡沒有完成偵測（沒有完成標記），狀態只看註冊表。
            let isHidden = headline != nil && TurnHeadline.shown(
                headline, status: SessionRowStatus(session: s, finish: nil)) == nil
            if isHidden { hidden += 1 }
            print("  \(mark) \(name.padded(14)) \(s.project.padded(22)) "
                  + "pid \(s.session.pid)  [\(describe(placement?.origin ?? .unknown))\(pane)]"
                  + "  帳號 \(accountLabel(sessionId: s.session.sessionId, board: board, sessionAccounts: sessionAccounts))"
                  + "  標題 \(kind)\(isHidden ? "（忙碌中，不畫）" : "")\(reason)")
        }
        print("標題     " + ["decide", "look", "noNeed", "—"].map {
            "\($0) \(headlineCounts[$0, default: 0])"
        }.joined(separator: " · ") + "（其中 \(hidden) 個忙碌中、不畫）")
        // 分區與面板同一支。⚠️ 這裡沒有完成標記，所以「可以看」只含寫了標記的那幾列。
        print("分區     " + sectionsLine(live, headlines: headlines, home: home))
        switch rex {
        case nil:
            print("Rex      Rex 掃描已在偏好設定關閉（沒有 pane 狀態；標成 Rex 的只靠父行程鏈）")
        case .missed(let why):
            print("Rex      這次掃不到：\(describe(why))"
                  + "（沒有 pane 狀態；標成 Rex 的只靠父行程鏈，**不代表**其他的不在 Rex）")
        case .scanned(let scan):
            let matched = placements.values.filter { $0.rexPane != nil }.count
            let partial = scan.isComplete ? "" : "（掃描不完整，失敗的呼叫 "
                + "\(scan.failedCalls.map(String.init) ?? "—")、丟掉的 block \(scan.skippedBlocks)）"
            print("Rex      掃到 \(scan.blocks.count) 個 block，對得上 \(matched) 個活的 session\(partial)")
        }
        let kinds: [SessionOrigin] = [.rex, .herdr, .desktopApp, .terminal, .unknown]
        print("來源     " + kinds.map { kind in
            "\(describe(kind)) \(placements.values.filter { $0.origin == kind }.count)"
        }.joined(separator: " · "))
        // ── 每日長條圖 ──────────────────────────────────────────
        // ⚠️ 面板上那七根看起來一樣的「很矮」與「不知道」差很多，
        // 而圖上分不出一根 3% 與一根 0%。這裡印出數字。
        print(String(repeating: "─", count: 58))
        let barsOrNil = historyUsage?.sevenDay?.resetsAt.map {
            DailyUsage.bars(samples: UsageHistory().read(UsageHistory.defaultURL(home: home), now: now),
                            marks: WatchLog().read(WatchLog.defaultURL(home: home)),
                            resetsAt: $0, now: now)
        }
        if let bars = barsOrNil {
            let f = DateFormatter(); f.dateFormat = "M/d HH:mm"
            print("每日     7 天視窗切成七天（邊界＝resetsAt−7天，不是午夜）")
            var sum = 0
            for b in bars {
                let what: String
                switch b.state {
                case .notYet:              what = "還沒到"
                case .unknown:             what = "不知道（那時沒在看）"
                case .measured(let p):     what = "\(p)%"; sum += p
                case .unverified(let p):   what = "\(p)%  ⚠️ 日界附近沒紀錄，歸屬可能落在隔壁"; sum += p
                }
                print("  \(f.string(from: b.start)) → \(f.string(from: b.end))   \(what)")
            }
            // ⚠️ 「相加＝7 天已用」只在**七根都說得出數字**時才成立。
            // 有 unknown 的時候它本來就對不上 —— 把那句話無條件印出來，
            // 使用者會去追一個不存在的 bug（規矩 28）。
            let gaps = bars.filter { $0.state == .unknown }.count
            let pending = bars.filter { $0.state == .notYet }.count
            if gaps == 0 && pending == 0 {
                print("  七根相加 = \(sum)%   ← 必須等於上面 7 天那一欄，不等就是有 bug")
            } else {
                print("  已知的相加 = \(sum)%"
                      + "（\(gaps) 天不知道、\(pending) 天還沒到，所以**不會**等於 7 天那一欄）")
            }
        } else {
            print("每日     畫不出來：沒有 7 天窗口的重置時間")
        }

        // ── agent 樹 ────────────────────────────────────────────
        print(String(repeating: "─", count: 58))
        let projects = home.appendingPathComponent(".claude/projects")
        let resolver = SessionDirectoryResolver()
        let builder = AgentTreeBuilder()
        // ⚠️ 診斷是一次性行程，游標一定從 0 開始 —— 它每次都會整份重掃。
        // 那是對的：`--dump` 要回答「現在磁碟上是什麼」，不是「app 記得什麼」。
        var watcher = TranscriptWatcher()
        var journals = WorkflowJournalWatcher()
        for s in live {
            guard let paths = resolver.locate(sessionId: s.session.sessionId,
                                              projectsRoot: projects) else {
                print("Agent  \(shownName(s.session))：找不到 session 目錄")
                continue
            }
            let tree = builder.build(paths: paths,
                                     sessionId: s.session.sessionId,
                                     facts: watcher.update(paths.transcript),
                                     journals: &journals,
                                     sessionStartedAt: s.session.startedAt, now: now)
            let name = shownName(s.session)
            // ⚠️ 這一行原本寫「N 隻確定在跑」。一般 Agent subagent 改用代理量測之後
            // 那個「確定」就是謊 —— 說得出幾隻是推的，才有資格說總數。
            let likely = tree.likelyRunningAgentCount
            let suffix = likely > 0 ? "（其中 \(likely) 隻是由 transcript 活動推定的）" : ""
            print("Agent  \(name) · \(s.project)  →  \(tree.runningAgentCount) 隻在跑\(suffix)")
            // 收合那一行要與面板**同一套語彙**（規矩 28 / 43）：
            // 面板說「已完成 N · 失敗 M」，--dump 就不可以只說「已結束」。
            if let collapsed = AgentTally(tree.agents).collapsedText {
                print("         ╰ \(collapsed)")
            }
            for a in tree.agents {
                print("         ├ \(a.meta.agentType)  \(a.meta.description.prefix(40))"
                      + "  [\(describe(a.runState))\(a.outcome.map { " · " + describe($0) } ?? "")]"
                      + (a.isLinkedToTranscript ? "" : "  ⚠ transcript 內找不到對應的 tool_use"))
                for c in a.children {
                    print("         │  └ \(c.meta.agentType)  \(c.meta.description.prefix(36))")
                }
            }
            for wf in tree.workflows {
                print("         ├ workflow \(wf.workflowId)"
                      + (wf.latestPhase.map { " · \($0)" } ?? "")
                      + "  \(wf.finishedCount)/\(wf.total) 完成，\(wf.runningCount) 執行中")
                for a in wf.agents where a.runState == .running {
                    print("         │  ▶ \(a.meta.description.prefix(44))")
                }
            }
        }
        print(String(repeating: "─", count: 58))
    }

    /// 「分區」那一行，釘選與先放著照存下來的套。
    /// ⚠️ 只讀：不走 `PinStore.load`，那一支會把解不開的檔改名。
    static func sectionsLine(_ live: [LiveSession], headlines: [String: TurnHeadline],
                             home: URL) -> String {
        let file = PinStore.defaultURL(home: home)
        let data = try? Data(contentsOf: file)
        let board = data.flatMap { try? JSONDecoder().decode(PinBoard.self, from: $0) }
        // 不存在、空檔是「沒有存過」；有檔卻讀不懂要講。
        let unreadable = board == nil && data?.isEmpty != true
            && FileManager.default.fileExists(atPath: file.path)
        let rows = live.map {
            PanelRowSummary($0, finish: nil, headline: headlines[$0.session.sessionId],
                            idleSeconds: nil)
        }
        return PanelCaption.totals(PanelSections((board ?? PinBoard()).apply(to: rows)))
            + (unreadable ? "（pins.json 讀不懂，沒套用先放著）" : "")
    }

    /// 主機清單是本機指令（`rex hosts`，不連任何機器）。Rex 偏好關掉就一次都不執行。
    static func hostList(preferences: Preferences, read: () -> RexHosts?) -> RexHosts? {
        preferences.rexStatusOn ? read() : nil
    }

    /// 每台電腦一行。⚠️ 不連任何遠端、不印標題。
    static func machineLines(preferences: Preferences, hosts: RexHosts?,
                             local: MachineCounts) -> [String] {
        var tracker = RexHostsTracker()
        tracker.select(preferences.tickedMachineKeys)
        if let hosts {
            tracker.listStarted(now: Date())
            tracker.listRead(.success(hosts), now: Date())
        }
        let board = MachineBoard(preferences: preferences, rex: tracker, herdr: nil,
                                 local: local, now: Date())
        var lines = board.choices.map { c -> String in
            if c.isThisMac {
                let head = "這台 Mac\(c.name.map { "（\($0)）" } ?? "")  "
                guard let n = c.counts else { return head + "沒勾 · 不列、不計數" }
                return head + "顯示 · \(n.sessions) 個：\(n.needsYou) 等你、\(n.running) 執行、\(n.idle) 閒置"
            }
            let head = "\(c.name ?? c.id)  "
            switch c.state {
            case .unsupported(let why): return head + "不支援：\(why)"
            case .off:                  return head + "沒勾"
            default:                    return head + "勾了 · 沒有連（--dump 不連任何機器）· 計數 —"
            }
        }
        // 這裡沒有讀 herdr，所以 `missing` 只有 Rex 的；herdr 勾的另外說。
        lines += board.missing.map { "\($0.name ?? $0.id)  勾了 · 這次的清單裡沒有" }
        lines += preferences.tickedMachineKeys.filter { $0.hasPrefix(MachineCatalog.herdrPrefix) }
            .sorted().map { "\(preferences.machineNames?[$0] ?? $0)  勾了 · --dump 不讀 herdr" }
        return lines
    }

    /// 這次要不要掃 Rex。nil ＝ 使用者在偏好設定關掉了（**不是**掃不到）。
    static func rexOutcome(preferences: Preferences,
                           scan: () -> RexScanOutcome) -> RexScanOutcome? {
        preferences.rexStatusOn ? scan() : nil
    }

    /// 面板的短標不畫終端機與不知道（`SessionOrigin.shortLabel`）；診斷要分得出來。
    static func describe(_ origin: SessionOrigin) -> String {
        switch origin {
        case .terminal: return "終端機"
        case .unknown:  return "來源不明"
        default:        return origin.shortLabel
        }
    }

    static func describe(_ kind: TurnHeadline.Kind?) -> String {
        switch kind {
        case .decide: return "decide"
        case .look:   return "look"
        case .noNeed: return "noNeed"
        case nil:     return "—"
        }
    }

    static func describe(_ state: RexState) -> String {
        switch state {
        case .working: return "working"
        case .done:    return "done"
        case .idle:    return "idle"
        case .error:   return "error"
        case .blocked(.permission): return "blocked(permission)"
        case .blocked(.question):   return "blocked(question)"
        case .blocked(.unknown):    return "blocked(不知道)"
        case .unknown: return "unknown"
        }
    }

    static func describe(_ miss: RexMiss) -> String {
        switch miss {
        case .notInstalled:    return "找不到 rex"
        case .launchFailed:    return "rex 跑不起來"
        case .timedOut:        return "超過 \(Int(RexCommand.timeout)) 秒被收掉"
        case .failed(let code): return "rex 回 exit \(code.map { "\($0)" } ?? "—")（4 ＝ 連不上 server）"
        case .unreadable:      return "讀不懂 rex 的輸出"
        }
    }

    static func describe(_ r: AgentRunState) -> String {
        switch r {
        case .running: return "執行中"
        // ⚠️ 括號是刻意的：它是推定的，不是讀到的（見 `AgentActivity`）。
        case .likelyRunning: return "（推定在跑）"
        case .finished: return "已收尾"
        case .unknown: return "未知"
        }
    }

    /// 每個帳號的列、來源、年齡。⚠️ 只印名稱與數字 —— 帳號 id 裡有 uuid。
    static func accountLines(_ board: AccountBoard, now: Date) -> [String] {
        board.accounts.flatMap { account -> [String] in
            var lines = [account.name]
            if let failure = account.failure {
                lines.append("    \(AccountUsageCaption.text(for: failure))")
            }
            for row in account.rows {
                let label: String
                switch row.kind {
                case .fiveHour:          label = "5 小時"
                case .sevenDay:          label = "7 天"
                case .scoped(let name):  label = name ?? "分模型"
                case .unknown(let kind): label = "不認得的 \(kind)"
                }
                guard let measured = row.measuredAt else {
                    lines.append("    \(label)  —（沒有讀數）")
                    continue
                }
                let source: String
                switch row.source {
                case .report:     source = "報表"
                case .statusLine: source = "狀態列"
                case .claudeJSON: source = "~/.claude.json"
                case nil:         source = "來源不明"
                }
                let used = row.percent.map { "已用 \($0)%" } ?? "—"
                lines.append("    \(label)  \(used)（\(source)，\(Int(now.timeIntervalSince(measured))) 秒前）")
            }
            return lines
        }
    }

    static func accountLabel(sessionId: String, board: AccountBoard,
                             sessionAccounts: [String: String]) -> String {
        sessionAccounts[sessionId]
            .flatMap { id in board.accounts.first { $0.id == id }?.name } ?? "不知道"
    }

    /// 讀到的真實下場。⚠️ 沒有這一格代表**沒讀到**，不是「順利結束」。
    static func describe(_ o: AgentOutcome.Kind) -> String {
        switch o {
        case .completed: return "已完成"
        case .failed:    return "失敗"
        case .killed:    return "已停止"
        }
    }

    static func describe(_ f: Freshness) -> String {
        switch f {
        case .live: return "live（5 分鐘內）"
        case .aging(let m): return "aging（\(m) 分鐘前）"
        case .expired: return "expired（超過 60 分鐘，Claude Code 自己也會丟棄）"
        }
    }

    static func describeContext(_ p: StatusLinePayload) -> String {
        guard let used = p.contextUsedPercent else { return "context —（尚無讀數）" }
        // 與面板同一支（`ContextGauge`），不是第二份寫法（規矩 48）。
        // 門檻只影響顏色，這裡只拿文字。
        let gauge = ContextGauge(p, thresholds: .standard)
        let size = gauge?.windowLabel ?? "?"
        let tokens = gauge?.tokenLabel.map { " · \($0) tokens" } ?? ""
        return "context \(used)% of \(size)\(tokens)"
    }

    static func describe(_ w: UsageWindow?, now: Date) -> String {
        // ⚠️ nil 有**兩個**來源，而這一行看不出是哪一個：(a) 這個方案沒有這個窗口；
        // (b) `WindowExpiry` 因為 resets_at 已過而把它丟掉。以前只有 (a) 會發生，
        // 所以斷言 (a) 是對的；2026-09-21 讓 ~/.claude.json 也擋過期之後 (b) 就變成
        // 常態了（那個檔案從 09-17 凍住），再寫死 (a) 就是規矩 28 說的「診斷說謊」。
        // 要分辨得回去讀原始 JSON —— 在這裡不值得，所以誠實地寫出兩種可能。
        guard let w else { return "—（沒有讀數：這個方案沒有這個窗口，或它已經重置；都與 0% 不同）" }
        var s = "已用 \(w.percent)%"
        if let r = w.resetsAt {
            if let left = ResetTimestamp.remaining(until: r, now: now) {
                s += "，\(Int(left / 60)) 分鐘後重置"
            } else {
                s += "，重置時間已過"
            }
        }
        return s
    }

    static func outlookLine(_ outlook: UsageOutlook?) -> String {
        guard let o = outlook else { return "—（投射說不出話：窗口才剛重置，或讀數過期）" }
        let p = o.projection
        var out = String(format: "已過 %.0f%%，均速 %.2f %%/小時 → ",
                         p.elapsedFraction * 100, p.burnPerHour)
        switch p.outcome {
        case .resetsFirst(let n): out += "重置時約 \(n)%"
        case .exceedsWindow: out += o.exceedsConfirmed ? "會觸頂（兩個都同意）"
                                                       : "均速說 >100%，最近速率未證實"
        case .exhausted: out += "已觸頂"
        }
        switch o.burn {
        case .estimate(let e):
            out += String(format: "；最近 %.2f（%.2f–%.2f）", e.percentPerHour,
                          e.lowerPercentPerHour, e.upperPercentPerHour)
            out += o.trend == .faster ? " ↑" : o.trend == .slower ? " ↓" : " ＝"
        case .refused(let why):
            out += "；最近速率：\(OutlookCaption.refusalText(why))"
        }
        return out
    }
}

private extension String {
    func padded(_ n: Int) -> String {
        count >= n ? self : self + String(repeating: " ", count: n - count)
    }
}
