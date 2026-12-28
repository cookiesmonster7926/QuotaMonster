import Foundation

/// `pins.json` 的讀寫。寫法照 `Preferences`；權限固定 0600（裡面有標題與路徑）。
public enum PinStore {

    public static let relativePath = "Library/Application Support/QuotaMonster/pins.json"

    public static func defaultURL(home: URL) -> URL {
        home.appendingPathComponent(relativePath)
    }

    private static func decode(_ data: Data) -> PinBoard? {
        try? JSONDecoder().decode(PinBoard.self, from: data)
    }

    /// 不存在、空檔是空的；解不開的先改名成 `.bad` 再當空的。**不丟錯。**
    public static func load(_ url: URL) -> PinBoard {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return PinBoard() }
        if let board = decode(data) { return board }
        _ = moveAside(url)
        return PinBoard()
    }

    /// - Returns: false ＝ 沒寫。原檔讀不到、或壞掉而改名失敗時不蓋它。
    @discardableResult
    public static func save(_ board: PinBoard, to url: URL) -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(board) else { return false }
        let files = FileManager.default
        try? files.createDirectory(at: url.deletingLastPathComponent(),
                                   withIntermediateDirectories: true)
        if files.fileExists(atPath: url.path) {
            guard let old = try? Data(contentsOf: url) else { return false }
            if !old.isEmpty, decode(old) == nil, !moveAside(url) { return false }
        }
        // 先用 0600 建暫存檔再改名：整個過程都不會有一份別人讀得到的。
        let temporary = url.appendingPathExtension("tmp-\(UUID().uuidString)")
        guard files.createFile(atPath: temporary.path, contents: data,
                               attributes: [.posixPermissions: 0o600]) else { return false }
        guard rename(temporary.path, url.path) == 0 else {
            try? files.removeItem(at: temporary)
            return false
        }
        return true
    }

    private static func moveAside(_ url: URL) -> Bool {
        let bad = url.appendingPathExtension("bad")
        guard rename(url.path, bad.path) == 0 else { return false }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: bad.path)
        return true
    }
}
