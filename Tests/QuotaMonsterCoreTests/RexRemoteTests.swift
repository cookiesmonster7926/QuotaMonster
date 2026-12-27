import Foundation
import Testing
@testable import QuotaMonsterCore

private func run(_ json: String, exit: Int32 = 0, timedOut: Bool = false) -> HerdrRun {
    HerdrRun(exitCode: exit, stdout: Data(json.utf8), stderr: Data(), timedOut: timedOut, launchFailed: false)
}

@Suite("RexHosts —— `rex hosts --json`")
struct RexHostsParseTests {

    static let sample = """
    {"home":{"label":"MAC-HOME","endpoint":"e","this_machine":true,"reached":true},
     "hosts":[{"host":{"id":"h1","label":"WIN-DESKTOP","endpoints":["ssh://acct-a@win-desktop","https://win-desktop.example.invalid"],"updated_at":"t"},"from":"f","held":false},
              {"host":{"id":"h2","label":"LAB-BOX","endpoints":["ssh://lab-box"],"updated_at":"t"},"from":"f","held":true}],
     "warnings":[]}
    """

    @Test("取 id、label、home.label、https 位址")
    func parses() {
        let hosts = RexHosts.parse(Data(Self.sample.utf8))
        #expect(hosts == RexHosts(homeLabel: "MAC-HOME", hosts: [
            RexHost(id: "h1", label: "WIN-DESKTOP", httpsAddress: "https://win-desktop.example.invalid"),
            RexHost(id: "h2", label: "LAB-BOX", httpsAddress: nil, sshOnly: true)]))
    }

    @Test("位址：取第一個過得了驗證的 https；「只有 ssh」與其他沒有 https 的分得開", arguments: [
        (#"["https://a.example.invalid","https://b.example.invalid"]"#, "https://a.example.invalid", false),
        (#"["https://u@a.example.invalid","https://b.example.invalid"]"#, "https://b.example.invalid", false),
        (#"[7,"https://b.example.invalid"]"#, "https://b.example.invalid", false),
        (#"["ssh://a","ssh://b"]"#, nil, true),
        (#"["SSH://a"]"#, nil, true),
        (#"["ssh://a","http://a.example.invalid"]"#, nil, false),
        (#"["a.example.invalid"]"#, nil, false),
        (#"[]"#, nil, false),
        (#""https://a.example.invalid""#, nil, false),
    ] as [(String, String?, Bool)])
    func addresses(_ endpoints: String, _ address: String?, _ sshOnly: Bool) throws {
        let json = #"{"home":{},"hosts":[{"host":{"id":"h","label":"a","endpoints":\#(endpoints)}}]}"#
        let host = try #require(RexHosts.parse(Data(json.utf8))?.hosts.first)
        #expect(host.httpsAddress == address)
        #expect(host.sshOnly == sshOnly)
    }

    @Test("清單是空的 ≠ 讀不懂")
    func emptyIsNotUnreadable() {
        #expect(RexHosts.parse(Data(#"{"home":{"label":"M"},"hosts":[]}"#.utf8))
                == RexHosts(homeLabel: "M", hosts: []))
    }

    @Test("讀不懂回 nil，不是空清單", arguments: [
        "", "not json", "[]", "{}", #"{"hosts":[]}"#, #"{"home":{"label":"M"}}"#,
        #"{"home":{"label":"M"},"hosts":null}"#, #"{"home":{"label":"M"},"hosts":{"a":1}}"#,
        // 有項目但一個都認不得 ＝ 格式變了
        #"{"home":{"label":"M"},"hosts":[{"id":"h1","label":"a"}]}"#,
    ])
    func unreadable(_ json: String) {
        #expect(RexHosts.parse(Data(json.utf8)) == nil)
    }

    @Test("缺 id 或 label 的那一筆丟掉，其他照收；home 沒有 label 是 nil")
    func skipsBadEntries() {
        let json = #"{"home":{},"hosts":[{"host":{"id":"h1"}},{"host":{"label":"b"}},{"host":{"id":"h3","label":"OK"}}]}"#
        #expect(RexHosts.parse(Data(json.utf8))
                == RexHosts(homeLabel: nil, hosts: [RexHost(id: "h3", label: "OK", httpsAddress: nil)]))
    }

    @Test("執行失敗各是各的原因")
    func readRun() {
        #expect(RexHosts.read(run(Self.sample)).map(\.hosts.count) == .success(2))
        #expect(RexHosts.read(run(Self.sample, exit: 4)) == .failure(.failed(4)))
        #expect(RexHosts.read(run(Self.sample, timedOut: true)) == .failure(.timedOut))
        #expect(RexHosts.read(run("{}")) == .failure(.unreadable))
    }
}

@Suite("遠端 Rex 的 argv 與掃描結果")
struct RexRemoteScanTests {

    @Test("argv：-S https 位址、不自動啟動、遠端那支唯讀腳本", arguments: [
        "https://win-desktop.example.invalid", "https://win-desktop.example.invalid:7297",
        "https://100.64.0.1", "https://[fd00::1]:7297",
    ])
    func arguments(_ address: String) {
        #expect(RexCommand.remoteScanArguments(address: address)
                == ["--autostart=false", "--timeout", "8s", "-S", address,
                    "do", "-e", RexCommand.remoteScanScript, "--json"])
        #expect(RexCommand.remoteTimeout == 15)
        #expect(RexCommand.hostsArguments == ["--autostart=false", "hosts", "--json"])
    }

    @Test("不是合格的 https 位址 → nil：標籤、ssh、沒有 scheme、帳密、空白、控制字元", arguments: [
        "", "WIN-DESKTOP", "win-desktop.example.invalid", "//a.example.invalid",
        "ssh://a.example.invalid", "ssh://acct-a@a.example.invalid", "http://a.example.invalid",
        "unix:///tmp/rex.sock", "HTTPS://a.example.invalid", "-https://a.example.invalid", "--server=x",
        "https://", "https:///path", "https:a.example.invalid", "https://:7297",
        "https://acct-a@a.example.invalid", "https://acct-a:pw@a.example.invalid", "https://@a.example.invalid",
        " https://a.example.invalid", "https://a.example.invalid ", "https://a.example .invalid",
        "https://a.example.invalid/a b", "https://a.example.invalid\n", "https://a.example.invalid/\u{1}",
        "https://a.example.invalid\u{7F}", "https://a.example.invalid/\u{A0}",
        "https://-a.example.invalid", "https://a%40b.example.invalid", "https://電腦.example.invalid",
        "https://" + String(repeating: "a", count: 600),
    ])
    func rejectsAddress(_ address: String) {
        #expect(RexCommand.remoteScanArguments(address: address) == nil)
    }

    private func scan(_ blocks: String, failed: Int = 0, host: String = #""host_id":"host:r","#) -> HerdrRun {
        run(#"{\#(host)"sessions":1,"failed":\#(failed),"blocks":\#(blocks)}"#)
    }

    private func block(_ i: Int, _ records: String, host: String = #""host:r""#, title: String = "") -> String {
        #"{"session_id":"s","block_id":"b\#(i)","host_id":\#(host),\#(title)"records":\#(records)}"#
    }

    private func cc(_ state: String) -> String { #"[{"state":"\#(state)","app":"claude-code"}]"# }

    private func rows(_ r: HerdrRun) throws -> [RemoteSession] { try RexRemote.read(r).get().sessions }

    @Test("只算 claude-code 的 block；狀態逐一對應；沒有標題就是 nil")
    func mapsStates() throws {
        let states = ["working", "done", "idle", "blocked", "error", "brand-new"]
        var blocks = states.enumerated().map { block($0.offset, cc($0.element)) }
        blocks.append(block(90, #"[{"state":"working","app":"other-tool"}]"#))
        blocks.append(block(91, "{}"))
        let rows = try rows(scan("[\(blocks.joined(separator: ","))]"))
        #expect(rows.map(\.status) == [.working, .done, .idle, .blocked, .unknown, .unknown])
        #expect(rows.allSatisfy { $0.title == nil && $0.project == nil })
    }

    @Test("標題：claude-code 的 root 紀錄優先，沒有才用 block 的；child 與別的程式的不算")
    func titles() throws {
        let fromBlock = #""title":"from-block","#
        func rec(_ extra: String) -> String { #"[{"state":"idle","app":"claude-code"\#(extra)}]"# }
        let blocks = [
            block(1, rec(#","title":"from-record""#), title: fromBlock),
            block(2, rec(""), title: fromBlock),
            block(3, rec(#","title":" \u0007 ""#), title: fromBlock),
            block(4, rec(#","title":7"#), title: fromBlock),
            block(5, #"[{"state":"idle","app":"claude-code"},{"state":"idle","app":"claude-code","id":"c","title":"child"}]"#,
                  title: fromBlock),
            block(6, #"[{"state":"idle","app":"claude-code"},{"state":"idle","app":"other-tool","title":"foreign"}]"#),
            block(7, rec(""), title: #""title":"","#),
            block(8, rec(#","title":"only-record""#)),
            // root 是別的程式的、claude-code 只是底下的一筆
            block(9, #"[{"state":"idle","app":"other-tool","title":"foreign"},{"state":"idle","app":"claude-code","id":"c"}]"#),
        ]
        #expect(try rows(scan("[\(blocks.joined(separator: ","))]")).map(\.title) == [
            "from-record", "from-block", "from-block", "from-block", "from-block", nil, nil, "only-record", nil])
    }

    @Test("標題去控制字元、限長 200")
    func titleIsCleaned() throws {
        let long = String(repeating: "x", count: 300)
        let blocks = [
            block(1, cc("idle"), title: #""title":"a\u001b[31mb\nc\u009dd","#),
            block(2, cc("idle"), title: #""title":"\#(long)","#),
        ]
        let titles = try rows(scan("[\(blocks.joined(separator: ","))]")).map(\.title)
        #expect(titles == ["a[31mbcd", String(repeating: "x", count: 200)])
    }

    @Test("帶回那台的 host_id；沒回報或空字串 ＝ 不知道")
    func hostId() throws {
        #expect(try RexRemote.read(scan("{}")).get().hostId == "host:r")
        #expect(try RexRemote.read(scan("{}", host: "")).get().hostId == nil)
        #expect(try RexRemote.read(scan("{}", host: #""host_id":"","#)).get().hostId == nil)
    }

    @Test("child 在等人算在等人；別的程式的紀錄不影響狀態")
    func childAndForeignRecords() throws {
        let child = #"[{"state":"idle","app":"claude-code"},{"state":"blocked","id":"c","app":"claude-code"}]"#
        let other = #"[{"state":"idle","app":"claude-code"},{"state":"blocked","id":"c","app":"other-tool"}]"#
        let rows = try rows(scan("[\(block(1, child)),\(block(2, other))]"))
        #expect(rows.map(\.status) == [.blocked, .idle])
    }

    @Test("那台 Rex 上屬於第三台主機的 block 不算它的")
    func thirdHostBlocksExcluded() throws {
        let blocks = "[\(block(1, cc("idle"))),\(block(2, cc("working"), host: #""host:other""#))]"
        #expect(try rows(scan(blocks)).map(\.status) == [.idle])
    }

    @Test("讀不到不是沒有 session")
    func failuresAreNotEmpty() {
        #expect(RexRemote.read(run("", exit: 4)) == .failure(.failed(4)))
        #expect(RexRemote.read(run("", timedOut: true)) == .failure(.timedOut))
        #expect(RexRemote.read(run("junk")) == .failure(.unreadable))
        // 腳本跑完了，但裡面的呼叫失敗、什麼都沒拿到
        #expect(RexRemote.read(scan("{}", failed: 2)) == .failure(.unreadable))
        #expect(RexRemote.read(scan(#"[{"odd":1}]"#)) == .failure(.unreadable))
        // 真的沒有
        #expect(RexRemote.read(scan("{}")).map(\.sessions) == .success([]))
        // 有幾個呼叫失敗（block 剛好關掉）但讀得到其他的：照收
        #expect(RexRemote.read(scan("[\(block(1, cc("idle")))]", failed: 1)).map(\.sessions.count) == .success(1))
    }
}
