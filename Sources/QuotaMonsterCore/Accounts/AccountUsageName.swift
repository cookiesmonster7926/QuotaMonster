import Foundation

/// 帳號在畫面上叫什麼。不讀、不顯示 email。
public enum AccountUsageName {

    public static let nicknameLimit = 24

    /// 暱稱存在偏好裡用的鍵：設定資料夾的名字。預設帳號是 `default`
    /// （其他資料夾都是 `.claude-` 開頭，撞不到）。
    public static func key(configDir: URL?) -> String {
        configDir?.lastPathComponent ?? "default"
    }

    /// 去頭尾空白、夾到上限；空白的是 nil（＝沒設）。
    public static func nickname(_ raw: String?) -> String? {
        let cut = String((raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            .prefix(nicknameLimit)).trimmingCharacters(in: .whitespacesAndNewlines)
        return cut.isEmpty ? nil : cut
    }

    /// 與 `accounts` 同順序。暱稱 → 方案名稱 → 資料夾名去掉開頭的點 →「預設」；
    /// 撞名的全部補上資料夾名。
    public static func names(for accounts: [ClaudeAccount], nicknames: [String: String]) -> [String] {
        let folders = accounts.map { account in
            account.configDir.map { String($0.lastPathComponent.drop { $0 == "." }) } ?? "預設"
        }
        let bases = zip(accounts, folders).map { account, folder in
            nickname(nicknames[key(configDir: account.configDir)]) ?? account.planName ?? folder
        }
        return zip(bases, folders).map { base, folder in
            bases.filter { $0 == base }.count > 1 ? "\(base)（\(folder)）" : base
        }
    }
}
