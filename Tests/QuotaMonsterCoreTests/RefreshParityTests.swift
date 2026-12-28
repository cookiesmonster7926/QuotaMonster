import Testing
import Foundation
@testable import QuotaMonsterCore

// ── 舊寫法（f585605）照抄一份當對照。不可以拿新程式的任何一段來簡化它。 ──

private enum Legacy {
    static func transcript(_ sessionId: String, _ projectsRoot: URL) -> URL? {
        let fm = FileManager.default
        guard let slugs = try? fm.contentsOfDirectory(atPath: projectsRoot.path) else { return nil }
        var candidates: [(url: URL, hasDirectory: Bool, modified: Date)] = []
        for slug in slugs {
            let slugDir = projectsRoot.appendingPathComponent(slug)
            let transcript = slugDir.appendingPathComponent("\(sessionId).jsonl")
            guard fm.fileExists(atPath: transcript.path) else { continue }
            var isDir: ObjCBool = false
            let hasDirectory = fm.fileExists(
                atPath: slugDir.appendingPathComponent(sessionId).path,
                isDirectory: &isDir) && isDir.boolValue
            let modified = (try? fm.attributesOfItem(atPath: transcript.path))?[.modificationDate]
                as? Date
            candidates.append((transcript, hasDirectory, modified ?? .distantPast))
        }
        return candidates.sorted {
            $0.hasDirectory != $1.hasDirectory ? $0.hasDirectory : $0.modified > $1.modified
        }.first?.url
    }

    static func locate(_ sessionId: String, _ projectsRoot: URL) -> SessionPaths? {
        let fm = FileManager.default
        guard let slugs = try? fm.contentsOfDirectory(atPath: projectsRoot.path) else { return nil }
        for slug in slugs {
            let slugDir = projectsRoot.appendingPathComponent(slug)
            let dir = slugDir.appendingPathComponent(sessionId)
            let transcript = slugDir.appendingPathComponent("\(sessionId).jsonl")
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else { continue }
            guard fm.fileExists(atPath: transcript.path) else { continue }
            return SessionPaths(transcript: transcript, sessionDirectory: dir)
        }
        return nil
    }

    static func mtime(_ agentId: String, _ directory: URL) -> Date? {
        let jsonl = directory.appendingPathComponent("agent-\(agentId).jsonl")
        return (try? FileManager.default.attributesOfItem(atPath: jsonl.path))?[.modificationDate]
            as? Date
    }
    static func isFresh(_ agentId: String, _ directory: URL, _ start: Date, _ now: Date) -> Bool {
        guard let mtime = mtime(agentId, directory),
              mtime.timeIntervalSince(now) <= AgentActivity.futureTolerance else { return false }
        return mtime > start
    }

    static func build(paths: SessionPaths, sessionId: String, facts: TranscriptFacts,
                      journals: inout WorkflowJournalWatcher, start: Date, now: Date) -> AgentTree {
        let fm = FileManager.default
        let reader = AgentMetaReader()
        let subagents = paths.subagents

        let plain = ((try? fm.contentsOfDirectory(atPath: subagents.path)) ?? [])
            .compactMap { reader.read(subagents.appendingPathComponent($0)) }
            .filter { !$0.isWorkflowAgent }
            .filter { isFresh($0.agentId, subagents, start, now) }
            .sorted { $0.agentId < $1.agentId }

        var childrenOf: [String: [AgentMeta]] = [:]
        var roots: [AgentMeta] = []
        let known = Set(plain.map(\.agentId))
        for m in plain {
            if let p = m.parentAgentId, known.contains(p) {
                childrenOf[p, default: []].append(m)
            } else {
                roots.append(m)
            }
        }
        func node(_ m: AgentMeta) -> AgentNode {
            let outcome = facts.outcomes[m.agentId]?.kind
            let state: AgentRunState
            if outcome == .killed {
                state = .finished
            } else if AgentActivity.isLikelyRunning(lastWrite: mtime(m.agentId, subagents), now: now) {
                state = .likelyRunning
            } else if outcome != nil {
                state = .finished
            } else {
                state = .unknown
            }
            return AgentNode(
                meta: m, runState: state, outcome: outcome,
                children: (childrenOf[m.agentId] ?? []).sorted { $0.agentId < $1.agentId }.map(node),
                isLinkedToTranscript: m.toolUseId.map(facts.toolUseIds.contains) ?? false)
        }

        var groups: [WorkflowGroup] = []
        let root = subagents.appendingPathComponent("workflows")
        for wfId in ((try? fm.contentsOfDirectory(atPath: root.path)) ?? []).sorted() {
            let dir = root.appendingPathComponent(wfId)
            guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { continue }
            let metas = names
                .compactMap { reader.read(dir.appendingPathComponent($0)) }
                .filter { isFresh($0.agentId, dir, start, now) }
                .sorted { $0.agentId < $1.agentId }
            guard !metas.isEmpty else { continue }
            let journalURL = dir.appendingPathComponent("journal.jsonl")
            var journal = journals.update(journalURL)
            if journals.unreadableStreak(of: journalURL) > AgentTreeBuilder.journalUnreadableGrace {
                journal = WorkflowJournal()
            }
            let runState = WorkflowRunStateReader().read(runId: wfId, in: paths.workflowRuns)
            let terminated = runState?.isTerminal ?? false
            let agents = metas.map { m in
                AgentNode(meta: m,
                          runState: terminated ? .finished
                                  : journal.running.contains(m.agentId) ? .running
                                  : journal.finished.contains(m.agentId) ? .finished
                                  : .unknown)
            }
            groups.append(WorkflowGroup(workflowId: wfId, latestPhase: journal.latestPhase,
                                        agents: agents, runStatus: runState?.status,
                                        runDuration: runState?.duration))
        }
        return AgentTree(sessionId: sessionId, agents: roots.map(node), workflows: groups)
    }
}

// ── 合成資料 ─────────────────────────────────────────────────

private extension FakeProjects {
    func meta(_ dir: String, _ agent: String, type: String = "general-purpose",
              description: String? = nil, parent: String? = nil, toolUse: String? = nil) throws {
        var d: [String: Any] = ["agentType": type, "spawnDepth": parent == nil ? 1 : 2,
                                "description": description ?? "task \(agent)"]
        if let parent { d["parentAgentId"] = parent }
        if let toolUse { d["toolUseId"] = toolUse }
        let data = try JSONSerialization.data(withJSONObject: d, options: [.sortedKeys])
        try put("\(dir)/agent-\(agent).meta.json", String(decoding: data, as: UTF8.self))
    }
    func agent(_ dir: String, _ agent: String, modified: Date, type: String = "general-purpose",
               parent: String? = nil, toolUse: String? = nil) throws {
        try meta(dir, agent, type: type, parent: parent, toolUse: toolUse)
        try put("\(dir)/agent-\(agent).jsonl", modified: modified)
    }
}

private struct World {
    let p: FakeProjects
    let now = Date()
    let start: Date
    let ids = (0..<30).map(FakeProjects.id)

    /// 第 i 個 session 住在哪個資料夾。
    func slug(_ i: Int) -> String { FakeProjects.slug((i * 7 + 3) % 120) }
    func subagents(_ i: Int) -> String { "\(slug(i))/\(ids[i])/subagents" }
    func workflow(_ i: Int) -> String { "\(subagents(i))/workflows/wf_\(i)" }

    /// 30 個 session、120 個專案資料夾、300 個 agent。
    /// 0–19 有兄弟目錄、20–25 只有 transcript、26–29 什麼都沒有。
    init() throws {
        p = try FakeProjects(slugs: 120)
        start = now.addingTimeInterval(-3600)
        for i in 0..<26 {
            try p.transcript(slug(i), ids[i], modified: now.addingTimeInterval(-60))
            guard i < 20 else { continue }
            try p.sessionDir(slug(i), ids[i])
            for a in 0..<12 {
                // 剛寫過、安靜很久、上一輪留下的，三種輪流。
                let age: TimeInterval = [5, 600, 90_000][a % 3]
                try p.agent(subagents(i), "a\(i)x\(a)", modified: now.addingTimeInterval(-age),
                            parent: a % 4 == 1 ? "a\(i)x\(a - 1)" : nil, toolUse: "toolu_\(i)_\(a)")
            }
            for a in 0..<3 {
                try p.agent(workflow(i), "w\(i)x\(a)", modified: now.addingTimeInterval(-5),
                            type: "workflow-subagent")
            }
            try p.put("\(workflow(i))/journal.jsonl",
                      #"{"type":"started","agentId":"w\#(i)x0"}"# + "\n")
            if i % 2 == 0 {
                try p.put("\(slug(i))/\(ids[i])/workflows/wf_\(i).json",
                          #"{"status":"completed","durationMs":1000}"#)
            }
        }
        // 撞號：同一個 id 在另一個資料夾只有 transcript；另一個資料夾只有目錄（殘影）。
        try p.transcript("-tmp-proj-100", ids[0], modified: now.addingTimeInterval(-10))
        try p.sessionDir("-tmp-proj-101", ids[1])
        try p.transcript("-tmp-proj-102", ids[20], modified: now.addingTimeInterval(-500))
    }
}

/// 一拍接一拍，長壽的查找器與建樹器要跟「每拍從零來」的舊寫法一模一樣。
@Suite("重新整理的快取 — 新舊對照")
struct RefreshParityTests {

    @Test("30 session／120 專案／300 agent，中間增刪檔案，每拍的路徑與樹完全相同")
    func cachedResultsMatchTheOldCodeOnEveryTick() throws {
        let w = try World()
        let p = w.p
        defer { p.destroy() }
        var locator = SessionLocator()
        let builder = AgentTreeBuilder()
        var journalsNew = WorkflowJournalWatcher(), journalsOld = WorkflowJournalWatcher()

        var facts = TranscriptFacts()
        func notify(_ agent: String, _ status: String) {
            facts.ingest(#"{"type":"queue-operation","operation":"enqueue","content":"<task-notification>\n<task-id>"#
                + agent + #"</task-id>\n<status>"# + status
                + #"</status>\n<summary>Agent \"x\" finished</summary>\n</task-notification>"}"#)
        }

        let outside = p.fm.temporaryDirectory
            .appendingPathComponent("qm-outside-\(UUID().uuidString)", isDirectory: true)
        try p.fm.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? p.fm.removeItem(at: outside) }

        let steps: [(name: String, change: () throws -> Void)] = [
            ("第一拍", {}),
            ("什麼都沒變", {}),
            ("找不到的長出 transcript", { try p.transcript("-tmp-proj-050", w.ids[26]) }),
            ("沒目錄的在別處長出目錄與第二份", {
                try p.transcript("-tmp-proj-110", w.ids[21], modified: w.now.addingTimeInterval(-9000))
                try p.sessionDir("-tmp-proj-110", w.ids[21])
            }),
            ("撞號的另一份變成比較新", {
                try p.stamp("-tmp-proj-102/\(w.ids[20]).jsonl", w.now)
            }),
            ("殘影補上 transcript", { try p.transcript("-tmp-proj-101", w.ids[1]) }),
            ("刪掉原本那份", {
                try p.remove("\(w.slug(1))/\(w.ids[1]).jsonl")
                try p.remove("\(w.slug(22))/\(w.ids[22]).jsonl")
            }),
            ("兄弟目錄整個刪掉", { try p.remove("\(w.slug(2))/\(w.ids[2])") }),
            ("session 搬到新的專案資料夾", {
                try p.makeSlug("-tmp-proj-new")
                try p.fm.moveItem(atPath: p.path("\(w.slug(3))/\(w.ids[3])"),
                                  toPath: p.path("-tmp-proj-new/\(w.ids[3])"))
                try p.fm.moveItem(atPath: p.path("\(w.slug(3))/\(w.ids[3]).jsonl"),
                                  toPath: p.path("-tmp-proj-new/\(w.ids[3]).jsonl"))
            }),
            ("整個專案資料夾刪掉", { try p.remove(w.slug(4)) }),
            ("多一隻、少一隻", {
                try p.agent(w.subagents(5), "late", modified: w.now)
                try p.remove("\(w.subagents(5))/agent-a5x0.meta.json")
                try p.remove("\(w.subagents(5))/agent-a5x3.jsonl")
            }),
            ("meta 改內容（長度相同）", {
                try p.meta(w.subagents(6), "a6x0", description: "TASK a6x0", toolUse: "toolu_6_0")
            }),
            ("meta 寫到一半", { try p.put("\(w.subagents(6))/agent-a6x3.meta.json", #"{"agentTy"#) }),
            ("meta 補完", { try p.meta(w.subagents(6), "a6x3", description: "done now") }),
            ("舊的 agent 又動起來、活的變舊", {
                try p.stamp("\(w.subagents(7))/agent-a7x2.jsonl", w.now)
                try p.stamp("\(w.subagents(7))/agent-a7x0.jsonl", w.now.addingTimeInterval(-90_000))
            }),
            ("journal 多一行、run 狀態改掉", {
                try p.put("\(w.workflow(9))/journal.jsonl",
                          #"{"type":"started","agentId":"w9x0"}"# + "\n"
                          + #"{"type":"started","agentId":"w9x1"}"# + "\n")
                try p.put("\(w.slug(10))/\(w.ids[10])/workflows/wf_10.json", #"{"status":"killed"}"#)
            }),
            ("母 transcript 回報下場", { notify("a11x0", "killed"); notify("a11x4", "completed") }),
            ("agent 的 jsonl 是指到外面的符號連結", {
                let target = outside.appendingPathComponent("real.jsonl")
                try Data("{}\n".utf8).write(to: target)
                try p.fm.setAttributes([.modificationDate: w.now.addingTimeInterval(-90_000)],
                                       ofItemAtPath: target.path)
                try p.meta(w.subagents(12), "linked")
                try p.fm.createSymbolicLink(atPath: p.path("\(w.subagents(12))/agent-linked.jsonl"),
                                            withDestinationPath: target.path)
            }),
            ("專案資料夾本身是符號連結", {
                let target = outside.appendingPathComponent("slug", isDirectory: true)
                try p.fm.createDirectory(at: target, withIntermediateDirectories: true)
                try p.fm.createSymbolicLink(atPath: p.path("-tmp-proj-linked"),
                                            withDestinationPath: target.path)
                try p.transcript("-tmp-proj-linked", w.ids[27])
                try p.sessionDir("-tmp-proj-linked", w.ids[27])
            }),
            ("連結指到的資料夾裡刪掉 transcript", {
                try p.remove("-tmp-proj-linked/\(w.ids[27]).jsonl")
            }),
        ]

        var sawTrees = 0
        for step in steps {
            try step.change()
            locator.beginTick()
            for id in w.ids {
                let new = locator.locate(sessionId: id, projectsRoot: p.root)
                let old = Legacy.locate(id, p.root)
                #expect(new?.transcript.path == old?.transcript.path, "\(step.name) locate \(id)")
                #expect(new?.sessionDirectory.path == old?.sessionDirectory.path,
                        "\(step.name) locate dir \(id)")
                #expect(locator.transcript(sessionId: id, projectsRoot: p.root)
                        == Legacy.transcript(id, p.root), "\(step.name) transcript \(id)")
                guard let new, let old else { continue }
                let newTree = builder.build(paths: new, sessionId: id, facts: facts,
                                            journals: &journalsNew,
                                            sessionStartedAt: w.start, now: w.now)
                let oldTree = Legacy.build(paths: old, sessionId: id, facts: facts,
                                           journals: &journalsOld, start: w.start, now: w.now)
                #expect(newTree == oldTree, "\(step.name) tree \(id)")
                sawTrees += 1
            }
            journalsNew.sweep()
            journalsOld.sweep()
        }
        // 對照沒有空轉。
        #expect(sawTrees > 300)
    }

    // ── meta 快取 ──────────────────────────────────────────────

    func oneSession(_ agents: Int = 3) throws -> (p: FakeProjects, paths: SessionPaths, dir: String) {
        let p = try FakeProjects()
        let id = FakeProjects.id(0)
        try p.transcript("-tmp-a", id)
        let dir = "-tmp-a/\(id)/subagents"
        for a in 0..<agents { try p.agent(dir, "m\(a)", modified: Date()) }
        let paths = try #require(SessionDirectoryResolver()
            .locate(sessionId: id, projectsRoot: p.root))
        return (p, paths, dir)
    }

    func build(_ builder: AgentTreeBuilder, _ paths: SessionPaths, now: Date = Date()) -> AgentTree {
        var journals = WorkflowJournalWatcher()
        return builder.build(paths: paths, sessionId: "s", facts: TranscriptFacts(),
                             journals: &journals,
                             sessionStartedAt: now.addingTimeInterval(-3600), now: now)
    }

    @Test("meta 沒變就不重讀；改過的那一份才重讀")
    func unchangedMetaIsNotReadAgain() throws {
        let s = try oneSession()
        defer { s.p.destroy() }
        let builder = AgentTreeBuilder()
        _ = build(builder, s.paths)
        #expect(builder.metaReads == 3)
        _ = build(builder, s.paths)
        #expect(builder.metaReads == 3)

        try s.p.meta(s.dir, "m1", description: "changed")
        let tree = build(builder, s.paths)
        #expect(builder.metaReads == 4)
        #expect(tree.agents.first { $0.meta.agentId == "m1" }?.meta.description == "changed")
    }

    @Test("原地改寫、長度與 mtime 都還原，仍然讀得到新的")
    func sameSizeAndMtimeRewriteIsStillSeen() throws {
        let s = try oneSession(1)
        defer { s.p.destroy() }
        let file = "\(s.dir)/agent-m0.meta.json"
        let stamp = Date(timeIntervalSince1970: 1_700_000_000)
        try s.p.meta(s.dir, "m0", description: "aaaa")
        try s.p.stamp(file, stamp)
        let builder = AgentTreeBuilder()
        _ = build(builder, s.paths)

        let handle = try FileHandle(forUpdating: URL(fileURLWithPath: s.p.path(file)))
        let text = String(decoding: try #require(try handle.readToEnd()), as: UTF8.self)
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: Data(text.replacingOccurrences(of: "aaaa", with: "bbbb").utf8))
        try handle.close()
        try s.p.stamp(file, stamp)
        #expect(build(builder, s.paths).agents.first?.meta.description == "bbbb")
    }

    @Test("一陣子沒人問的 meta 要放掉，快取不會一直長")
    func unusedEntriesAreEvicted() throws {
        let a = try oneSession(3), b = try oneSession(2)
        defer { a.p.destroy(); b.p.destroy() }
        let builder = AgentTreeBuilder()
        let t0 = Date()
        _ = build(builder, a.paths, now: t0)
        _ = build(builder, b.paths, now: t0)
        #expect(builder.cachedMetaCount == 5)
        for step in 1...40 { _ = build(builder, b.paths, now: t0.addingTimeInterval(Double(step) * 3)) }
        #expect(builder.cachedMetaCount == 2)
        #expect(builder.metaReads == 5, "還在問的那兩份不可以被放掉又重讀")
    }

    @Test("讀 mtime 的新寫法跟 attributesOfItem 給的是同一個時刻，符號連結也不跟過去")
    func modifiedAtMatchesFoundation() throws {
        let p = try FakeProjects()
        defer { p.destroy() }
        try p.put("real", modified: Date(timeIntervalSince1970: 1_600_000_000.25))
        try p.fm.createSymbolicLink(atPath: p.path("link"), withDestinationPath: p.path("real"))
        for name in ["real", "link"] {
            let url = URL(fileURLWithPath: p.path(name), isDirectory: false)
            let foundation = try p.fm.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
            let ours = try #require(AgentTreeBuilder.modifiedAt(url))
            #expect(abs(ours.timeIntervalSince(try #require(foundation))) < 0.000_001, "\(name)")
        }
        #expect(AgentTreeBuilder.modifiedAt(URL(fileURLWithPath: p.path("gone"),
                                                isDirectory: false)) == nil)
    }
}
