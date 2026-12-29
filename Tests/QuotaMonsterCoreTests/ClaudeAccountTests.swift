import Foundation
import Testing
import QuotaMonsterCore

@Suite("ClaudeAccount —— 找出這台上的帳號")
struct ClaudeAccountTests {

    private let home = URL(fileURLWithPath: "/fake/home")

    private func config(_ uuid: String?, plan: String? = nil) -> String {
        var fields: [String] = []
        if let uuid { fields.append(#""accountUuid":"\#(uuid)""#) }
        if let plan { fields.append(#""planDisplayName":"\#(plan)""#) }
        fields.append(#""organizationType":"claude_max""#)
        return #"{"oauthAccount":{\#(fields.joined(separator: ","))}}"#
    }

    private func discover(_ files: [String: String], entries: [String]) -> [ClaudeAccount] {
        ClaudeAccount.discover(home: home, entries: entries) { url in
            files[url.path].map { Data($0.utf8) }
        }
    }

    @Test("預設帳號不帶 configDir；其他帳號帶；方案名稱沒有就是 nil")
    func defaultAndOthers() {
        let got = discover([
            "/fake/home/.claude.json": config("uuid-a", plan: "Plan A"),
            "/fake/home/.claude-acct-b/.claude.json": config("uuid-b"),
        ], entries: [".claude-acct-b", ".claude.json", ".claude", "Documents"])
        #expect(got == [
            ClaudeAccount(configDir: nil, accountUUID: "uuid-a", planName: "Plan A"),
            ClaudeAccount(configDir: URL(fileURLWithPath: "/fake/home/.claude-acct-b"),
                          accountUUID: "uuid-b", planName: nil),
        ])
    }

    @Test("只看 .claude-* 這種目錄名")
    func onlyCandidates() {
        let got = discover([
            "/fake/home/.claude/.claude.json": config("uuid-x"),
            "/fake/home/claude-y/.claude.json": config("uuid-y"),
            "/fake/home/.claudez/.claude.json": config("uuid-z"),
        ], entries: [".claude", "claude-y", ".claudez"])
        #expect(got == [])
    }

    @Test("沒有 oauthAccount、壞檔、讀不到的不算")
    func requiresAccount() {
        let got = discover([
            "/fake/home/.claude.json": #"{"numStartups":1}"#,
            "/fake/home/.claude-bad/.claude.json": "{",
            "/fake/home/.claude-null/.claude.json": #"{"oauthAccount":null}"#,
        ], entries: [".claude-bad", ".claude-null", ".claude-missing"])
        #expect(got == [])
    }

    @Test("同一個 uuid 只留一個（預設的優先）；沒有 uuid 的不互相去重")
    func deduplicates() {
        let got = discover([
            "/fake/home/.claude.json": config("uuid-a"),
            "/fake/home/.claude-copy/.claude.json": config("uuid-a", plan: "Plan B"),
            "/fake/home/.claude-n1/.claude.json": config(nil),
            "/fake/home/.claude-n2/.claude.json": config(nil),
        ], entries: [".claude-n2", ".claude-copy", ".claude-n1"])
        #expect(got.map { $0.configDir?.lastPathComponent } == [nil, ".claude-n1", ".claude-n2"])
        #expect(got.first?.planName == nil)
    }

    @Test("同一個資料夾換了帳號，id 要跟著換；不同資料夾 id 不同")
    func identity() {
        let a = ClaudeAccount(configDir: nil, accountUUID: "uuid-a", planName: nil)
        let b = ClaudeAccount(configDir: nil, accountUUID: "uuid-b", planName: nil)
        let c = ClaudeAccount(configDir: URL(fileURLWithPath: "/fake/c"), accountUUID: "uuid-a", planName: nil)
        #expect(Set([a.id, b.id, c.id]).count == 3)
        #expect(a.id == ClaudeAccount(configDir: nil, accountUUID: "uuid-a", planName: "P").id)
    }

    @Test("帳號型別只帶三個欄位：email、姓名、組織名不讀")
    func nothingPersonal() {
        let got = discover(["/fake/home/.claude.json":
            #"{"oauthAccount":{"accountUuid":"uuid-a","emailAddress":"x","displayName":"y","organizationName":"z"}}"#],
                           entries: [])
        #expect(got.count == 1)
        #expect(Mirror(reflecting: got[0]).children.compactMap(\.label) == ["configDir", "accountUUID", "planName"])
    }
}
