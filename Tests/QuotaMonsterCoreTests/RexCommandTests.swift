import Foundation
import Testing
@testable import QuotaMonsterCore

/// 掃描腳本跑在使用者正在用的 Rex 上，而 `rex do` 的腳本什麼都做得到（開分頁、送字、切畫面）。
/// 這一套守的是「腳本裡只有讀取」。改腳本要加新的呼叫 → 先查那個方法的文件，再改這裡的清單。
@Suite("RexCommand —— 唯讀掃描腳本與它的 argv")
struct RexCommandTests {

    /// ⚠️ `session.attach_all` 不是 `session.attach`：後者會讓這條連線變成那個 session 的 client。
    private static let allowed: Set<String> = [
        "server.status",
        "session.attach_all",
        "session.list_blocks",
        "com.superlogical.terminal.program_status",
    ]

    /// 別台機器那支多讀一個終端機標題，其他一樣。**這個方法不可以出現在本機那支。**
    private static let allowedRemote = allowed.union(["com.superlogical.terminal.title"])

    private func matches(_ pattern: String, in text: String) throws -> [String] {
        let re = try NSRegularExpression(pattern: pattern)
        return re.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            Range($0.range(at: $0.numberOfRanges - 1), in: text).map { String(text[$0]) }
        }
    }

    /// 一段腳本違反了哪些規定。空的 ＝ 只有讀取。
    private func violations(_ script: String, allowing allowed: Set<String> = Self.allowed) throws -> [String] {
        var out: [String] = []
        // `rex` 只能以 `rex.call("…"` 的樣子出現：不可以有 rex.session／rex.exec／rex.block／local r = rex
        let uses = try matches(#"\brex\b"#, in: script).count
        let literal = try matches(#"\brex\.call\(\s*"([^"]*)""#, in: script)
        if uses != literal.count { out.append("rex 有別的用法") }
        out += literal.filter { !allowed.contains($0) }.map { "方法 \($0)" }
        out += try matches(#"\b(io|os|require|load|loadstring|loadfile|dofile|package|_G)\b"#, in: script)
            .map { "Lua \($0)" }
        return out
    }

    @Test("出貨的腳本只呼叫清單裡的讀取方法")
    func scriptIsReadOnly() throws {
        #expect(try violations(RexCommand.scanScript) == [])
        let called = try matches(#"rex\.call\(\s*"([^"]*)""#, in: RexCommand.scanScript)
        #expect(Set(called) == Self.allowed)
    }

    @Test("遠端那支也只呼叫讀取方法")
    func remoteScriptIsReadOnly() throws {
        #expect(try violations(RexCommand.remoteScanScript, allowing: Self.allowedRemote) == [])
        let called = try matches(#"rex\.call\(\s*"([^"]*)""#, in: RexCommand.remoteScanScript)
        #expect(Set(called) == Self.allowedRemote)
    }

    /// 標題是使用者的內容：本機那支不帶（本機的標題 app 已經有）；`msg` 兩支都不帶。
    @Test("本機那支不帶標題，遠端那支帶；兩支都不帶 msg")
    func whoCarriesTitles() {
        #expect(!RexCommand.scanScript.contains("title"))
        #expect(RexCommand.remoteScanScript.contains("title = r.title"))
        #expect(!RexCommand.scanScript.contains("msg"))
        #expect(!RexCommand.remoteScanScript.contains("msg"))
    }

    @Test("守門本身認得出各種寫法的違規")
    func guardCatchesViolations() throws {
        #expect(try violations(#"rex.call("session.attach", {})"#) != [])
        #expect(try violations(#"rex.call("session.focus_block", {})"#) != [])
        #expect(try violations(#"rex.session.focus_block{ block_id = x }"#) != [])
        #expect(try violations(#"rex.block(x):write{ data = "y" }"#) != [])
        #expect(try violations(#"local m = "session.create"; rex.call(m)"#) != [])
        #expect(try violations(#"local r = rex; r.call("session.create")"#) != [])
        #expect(try violations(#"io.open("/tmp/x", "w")"#) != [])
    }

    @Test("argv：不自動啟動 server、每個請求有逾時、腳本用 -e 傳、回 JSON")
    func arguments() {
        #expect(RexCommand.scanArguments
                == ["--autostart=false", "--timeout", "3s", "do", "-e", RexCommand.scanScript, "--json"])
        #expect(!RexCommand.scanScript.hasPrefix("-"))
        #expect(RexCommand.timeout == 5)
    }

    @Test("啟動前把 REX_* 拿掉，其他的原樣留著")
    func environment() {
        #expect(RexCommand.environment(from: ["REX_SERVER": "https://elsewhere", "REX_BLOCK": "block:x",
                                              "HOME": "/Users/someone", "TREX_HOME": "1"])
                == ["HOME": "/Users/someone", "TREX_HOME": "1"])
    }

    @Test("候選路徑只有 Rex 自己的兩個位置 —— 不找 PATH 上叫 rex 的別的工具")
    func candidates() {
        let paths = RexCommand.candidatePaths(home: URL(fileURLWithPath: "/Users/someone")).map(\.path)
        #expect(paths == [
            "/Users/someone/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex",
            "/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex",
        ])
    }
}
