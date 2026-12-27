import Foundation
import Testing
import QuotaMonsterCore

@Suite("UsageReportCommand —— 問 claude 的那一句話")
struct UsageReportCommandTests {

    private let home = URL(fileURLWithPath: "/fake/home")

    @Test("argv 照量測過的那一組，一個都不少")
    func argv() {
        #expect(UsageReportCommand.arguments == [
            "-p", "/usage", "--output-format", "stream-json", "--verbose",
            "--no-session-persistence", "--setting-sources", "", "--strict-mcp-config",
        ])
        #expect(UsageReportCommand.timeout == 30)
    }

    static let dirty = [
        "CLAUDE_CONFIG_DIR": "/elsewhere", "CLAUDECODE": "1", "CLAUDE_CODE_OAUTH_TOKEN": "t",
        "ANTHROPIC_API_KEY": "k", "ANTHROPIC_BASE_URL": "u", "REX_SERVER": "s",
        "HOME": "/fake/home", "PATH": "/bin",
    ]

    private let exe = URL(fileURLWithPath: "/fake/tools/claude")

    @Test("CLAUDE*、ANTHROPIC*、REX_* 全拿掉；預設帳號不設 CLAUDE_CONFIG_DIR")
    func defaultEnvironment() {
        #expect(UsageReportCommand.environment(from: Self.dirty, configDir: nil, executable: exe)
                == ["HOME": "/fake/home", "PATH": "/fake/tools:/bin"])
    }

    @Test("其他帳號只多一個 CLAUDE_CONFIG_DIR")
    func otherAccountEnvironment() {
        let dir = URL(fileURLWithPath: "/fake/home/.claude-acct-b")
        #expect(UsageReportCommand.environment(from: Self.dirty, configDir: dir, executable: exe)
                == ["HOME": "/fake/home", "PATH": "/fake/tools:/bin", "CLAUDE_CONFIG_DIR": dir.path])
    }

    /// npm 裝的 `claude` 是 `#!/usr/bin/env node` 的腳本，GUI app 的 PATH 找不到 node。
    @Test("PATH 前面補執行檔的資料夾：原樣那個與解過符號連結那個，原本的留著")
    func pathGetsTheExecutableDirectories() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("qm-path-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let bin = root.appendingPathComponent("bin")
        let lib = root.appendingPathComponent("lib")
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        try fm.createDirectory(at: lib, withIntermediateDirectories: true)
        let target = lib.appendingPathComponent("cli.js")
        #expect(fm.createFile(atPath: target.path, contents: nil))
        let link = bin.appendingPathComponent("claude")
        try fm.createSymbolicLink(at: link, withDestinationURL: target)

        let env = UsageReportCommand.environment(from: ["PATH": "/bin:/usr/bin"],
                                                 configDir: nil, executable: link)
        #expect(env["PATH"] == "\(bin.path):\(lib.resolvingSymlinksInPath().path):/bin:/usr/bin")
    }

    @Test("原本沒有 PATH 或是空的：補系統預設的兩個，不留空白段", arguments: [[:], ["PATH": ""]])
    func pathWhenThereWasNone(all: [String: String]) {
        #expect(UsageReportCommand.environment(from: all, configDir: nil, executable: exe)["PATH"]
                == "/fake/tools:/usr/bin:/bin")
    }

    @Test("執行檔候選含 ~/.local/bin/claude")
    func candidates() {
        #expect(UsageReportCommand.candidatePaths(home: home).first?.path == "/fake/home/.local/bin/claude")
    }

    @Test("工作目錄固定，在 app 自己的資料夾底下，且不在每次刪掉的暫存區裡")
    func directories() {
        let own = "/fake/home/Library/Application Support/QuotaMonster/"
        let work = UsageReportCommand.workingDirectory(home: home).path
        let scratch = UsageReportCommand.scratchRoot(home: home).path
        #expect(work.hasPrefix(own))
        #expect(scratch.hasPrefix(own))
        #expect(work != scratch)
        #expect(!work.hasPrefix(scratch + "/"))
        #expect(work == UsageReportCommand.workingDirectory(home: home).path)
    }
}
