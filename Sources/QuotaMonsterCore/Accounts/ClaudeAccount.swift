import Foundation

/// 這台電腦上登入過的一個 Claude 帳號。由設定資料夾（`CLAUDE_CONFIG_DIR`）決定。
///
/// ⚠️ 只帶這三個欄位。設定檔裡的 email、姓名、組織名**不讀**。
/// ⚠️ 方案名稱只當標籤，畫哪幾欄由額度報表的列決定。`organizationType` 不讀：
/// 它對不同方案寫同一個值〔實測 2026-12-28〕。
public struct ClaudeAccount: Equatable, Sendable {
    /// nil ＝ 預設帳號（`~/.claude.json`，執行時不設 `CLAUDE_CONFIG_DIR`）。
    public let configDir: URL?
    /// 只用來去重與分辨「同一個資料夾換了帳號」。
    public let accountUUID: String?
    /// nil ＝ 不知道。
    public let planName: String?

    public init(configDir: URL?, accountUUID: String?, planName: String?) {
        self.configDir = configDir
        self.accountUUID = accountUUID
        self.planName = planName
    }

    /// 額度狀態用這個當鍵。帶帳號：資料夾裡換了人登入，舊數字不可以算在新帳號上。
    public var id: String { "\(configDir?.path ?? "default")|\(accountUUID ?? "")" }

    /// 候選是 `~/.claude.json` 與 `~/.claude-*/.claude.json`，有 `oauthAccount` 才算。
    /// 同一個 `accountUuid` 只留第一個（預設帳號排最前，其餘照資料夾名）。
    ///
    /// - Parameters:
    ///   - entries: 家目錄底下的名字。
    ///   - read: 讀檔；讀不到回 nil。
    public static func discover(home: URL, entries: [String], read: (URL) -> Data?) -> [ClaudeAccount] {
        let dirs: [URL?] = [nil] + entries.filter { $0.hasPrefix(".claude-") }.sorted()
            .map { home.appendingPathComponent($0) }
        var seen: Set<String> = []
        var found: [ClaudeAccount] = []
        for dir in dirs {
            guard let data = read((dir ?? home).appendingPathComponent(".claude.json")),
                  let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let oauth = root["oauthAccount"] as? [String: Any]
            else { continue }
            let uuid = nonEmpty(oauth["accountUuid"])
            if let uuid, !seen.insert(uuid).inserted { continue }
            found.append(ClaudeAccount(configDir: dir, accountUUID: uuid,
                                       planName: nonEmpty(oauth["planDisplayName"])))
        }
        return found
    }

    private static func nonEmpty(_ any: Any?) -> String? {
        (any as? String).flatMap { $0.isEmpty ? nil : $0 }
    }
}
