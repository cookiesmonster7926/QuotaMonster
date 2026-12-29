import Foundation

/// 狀態列快取算在哪一個帳號頭上。payload 裡沒有帳號，只能靠寫它的那個 session。
public enum AccountUsageAttribution {

    /// - Parameters:
    ///   - sessionDirs: **還活著的** session → 設定目錄（`SessionAccountResolver`）。
    ///   - hadMultipleAccounts: 這次執行中看過兩個以上帳號。
    /// - Returns: `ClaudeAccount.id` → 歸給它的 payload。歸不出來的不在任何一格裡。
    public static func assign(accounts: [ClaudeAccount], sessionDirs: [String: ProcessConfigDir],
                              statusLine: [StatusLinePayload],
                              hadMultipleAccounts: Bool) -> [String: [StatusLinePayload]] {
        // 一直只有一個帳號、也沒有 session 指到別的目錄：不分了，全部是它的。
        if !hadMultipleAccounts, accounts.count == 1, let only = accounts.first,
           sessionDirs.values.allSatisfy({ $0 == .unknown || matches($0, only) }) {
            return [only.id: statusLine]
        }
        var out: [String: [StatusLinePayload]] = [:]
        for payload in statusLine {
            guard let id = payload.sessionId, let dir = sessionDirs[id],
                  let account = accounts.first(where: { matches(dir, $0) })
            else { continue }
            out[account.id, default: []].append(payload)
        }
        return out
    }

    private static func matches(_ dir: ProcessConfigDir, _ account: ClaudeAccount) -> Bool {
        switch dir {
        case .default:
            return account.configDir == nil
        case .directory(let path):
            return account.configDir.map { trimmed($0.path) == trimmed(path) } ?? false
        case .unknown:
            return false
        }
    }

    private static func trimmed(_ path: String) -> String {
        var out = path
        while out.count > 1, out.hasSuffix("/") { out.removeLast() }
        return out
    }
}
