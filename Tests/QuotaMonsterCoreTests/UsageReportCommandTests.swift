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

    @Test("CLAUDE*、ANTHROPIC*、REX_* 全拿掉；預設帳號不設 CLAUDE_CONFIG_DIR")
    func defaultEnvironment() {
        #expect(UsageReportCommand.environment(from: Self.dirty, configDir: nil)
                == ["HOME": "/fake/home", "PATH": "/bin"])
    }

    @Test("其他帳號只多一個 CLAUDE_CONFIG_DIR")
    func otherAccountEnvironment() {
        let dir = URL(fileURLWithPath: "/fake/home/.claude-acct-b")
        #expect(UsageReportCommand.environment(from: Self.dirty, configDir: dir)
                == ["HOME": "/fake/home", "PATH": "/bin", "CLAUDE_CONFIG_DIR": dir.path])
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
