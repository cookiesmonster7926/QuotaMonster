import Foundation

/// 向 `claude` 要額度報表的那一句話：argv、環境、去哪裡找執行檔、在哪個資料夾跑。
///
/// 〔實測 2026-12-28，Claude Code 2.1.358〕這組參數約 4.7 秒、token 與費用都是 0，
/// 跑完 `~/.claude` 底下的 projects 與 sessions 項目數不變。
public enum UsageReportCommand {

    public static let arguments = [
        "-p", "/usage", "--output-format", "stream-json", "--verbose",
        "--no-session-persistence", "--setting-sources", "", "--strict-mcp-config",
    ]

    /// 整個行程最多等多久。
    public static let timeout: TimeInterval = 30

    /// 給子行程的環境：拿掉 `CLAUDE*`、`ANTHROPIC*`、`REX_*`，非預設帳號再指定資料夾，
    /// PATH 前面補上 `executable` 所在的資料夾。
    ///
    /// 從某個 session 裡啟動 app 時，這些變數會讓它問到別的帳號、或改走 API key。
    public static func environment(from all: [String: String], configDir: URL?,
                                   executable: URL) -> [String: String] {
        var env = all.filter { pair in
            !["CLAUDE", "ANTHROPIC", "REX_"].contains { pair.key.hasPrefix($0) }
        }
        if let configDir { env["CLAUDE_CONFIG_DIR"] = configDir.path }
        env["PATH"] = path(prepending: executable, to: all["PATH"])
        return env
    }

    /// npm 裝的 `claude` 是 `#!/usr/bin/env node` 的腳本，而 GUI app 的 PATH 找不到 node
    /// （離開碼 127）。直譯器多半就在執行檔旁邊，或在它指過去的那個資料夾。
    private static func path(prepending executable: URL, to original: String?) -> String {
        var dirs = [executable.deletingLastPathComponent().path]
        let resolved = executable.resolvingSymlinksInPath().deletingLastPathComponent().path
        if resolved != dirs[0] { dirs.append(resolved) }
        // 空的 PATH 段代表「目前目錄」，不可以接出來。
        let rest = original.flatMap { $0.isEmpty ? nil : $0 } ?? "/usr/bin:/bin"
        return (dirs + [rest]).joined(separator: ":")
    }

    /// 第一個存在而且可執行的就是它。⚠️ 不靠 PATH：GUI app 的 PATH 沒有 `~/.local/bin`。
    public static func candidatePaths(home: URL) -> [URL] {
        [home.appendingPathComponent(".local/bin/claude"),
         home.appendingPathComponent(".claude/local/claude"),
         URL(fileURLWithPath: "/opt/homebrew/bin/claude"),
         URL(fileURLWithPath: "/usr/local/bin/claude")]
    }

    /// 子行程輸出的暫存區，每次一個子資料夾、讀完刪掉。
    public static func scratchRoot(home: URL) -> URL {
        home.appendingPathComponent("Library/Application Support/QuotaMonster/usage-report")
    }

    /// 子行程的工作目錄。**固定一個**：Claude Code 依工作目錄記專案，每次換新的可能越積越多〔推論〕。
    public static func workingDirectory(home: URL) -> URL {
        home.appendingPathComponent("Library/Application Support/QuotaMonster/usage-report-cwd")
    }
}
