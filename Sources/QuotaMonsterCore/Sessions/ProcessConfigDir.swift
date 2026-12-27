import Foundation

/// 一個 claude 行程用的是哪一個設定目錄（`CLAUDE_CONFIG_DIR`）—— 帳號就是由它決定。
///
/// **三態不可以併成兩態。** 「讀到了環境、裡面沒有這個變數」才是預設帳號；
/// 「讀不到」是不知道，併過去會把別的帳號的 session 算到預設帳號頭上。
public enum ProcessConfigDir: Equatable, Hashable, Sendable {
    /// 讀到了環境，確定沒有 `CLAUDE_CONFIG_DIR`，或值是空的。
    case `default`
    /// 行程指定的目錄，只拿掉尾端斜線。
    ///
    /// ⚠️ 明寫 `CLAUDE_CONFIG_DIR=<家目錄>/.claude` **不可以**併成 `default`：
    /// 設了這個變數時設定檔是 `<該目錄>/.claude.json`，沒設時是 `~/.claude.json`，
    /// 兩個是不同的檔。
    case directory(String)
    /// 讀不到、格式不對、截斷、或環境區是空的。
    case unknown

    private static let prefix = Array("CLAUDE_CONFIG_DIR=".utf8)

    /// 解 `sysctl(KERN_PROCARGS2)` 回的 bytes。版面：
    /// argc（Int32）、執行檔路徑、補零、argc 個 argv、環境變數、一個空字串、核心附的字串。
    /// 〔實測 macOS 27.2，用環境完全受控的子行程看的〕
    ///
    /// 整塊裡有使用者的金鑰：這裡只把 `CLAUDE_CONFIG_DIR` 的值轉成字串，其他只找結尾。
    ///
    /// ⚠️ 已知分不出來的一種：`argv[0]` 本身是空字串時，會被當成補零吃掉，argv 的計數往後
    /// 偏一格，第一個環境變數被算成 argv。claude 不會這樣啟動。
    public static func parse(processArguments bytes: [UInt8]) -> ProcessConfigDir {
        guard bytes.count > 4 else { return .unknown }
        // 本機端序；支援的機器（arm64、x86_64）都是 little-endian。
        let argc = bytes[0..<4].reversed().reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        guard argc > 0, argc <= UInt32(Int32.max) else { return .unknown }

        var cursor = 4
        /// 下一個以 NUL 結尾的字串。沒有結尾（截斷）回 nil。
        func nextString() -> Range<Int>? {
            guard cursor < bytes.count, let end = bytes[cursor...].firstIndex(of: 0) else { return nil }
            defer { cursor = end + 1 }
            return cursor..<end
        }

        guard nextString() != nil else { return .unknown }          // 執行檔路徑
        while cursor < bytes.count, bytes[cursor] == 0 { cursor += 1 }
        for _ in 0..<argc {
            guard nextString() != nil else { return .unknown }
        }

        var variables = 0
        var value: Range<Int>?
        while let entry = nextString() {
            if entry.isEmpty {
                // 走到環境區的結尾，前面看到的才算完整。
                guard variables > 0 else { return .unknown }
                guard let value, !value.isEmpty else { return .default }
                guard let path = String(bytes: bytes[value], encoding: .utf8) else { return .unknown }
                return .directory(trimmingTrailingSlashes(path))
            }
            variables += 1
            if value == nil, bytes[entry].starts(with: prefix) {
                value = (entry.lowerBound + prefix.count)..<entry.upperBound
            }
        }
        return .unknown
    }

    private static func trimmingTrailingSlashes(_ path: String) -> String {
        var out = path
        while out.count > 1, out.hasSuffix("/") { out.removeLast() }
        return out
    }
}
