import Foundation

/// `pins.json` 的讀寫。寫法照 `Preferences`；權限固定 0600（裡面有標題與路徑）。
public enum PinStore {

    public static let relativePath = "Library/Application Support/QuotaMonster/pins.json"

    public static func defaultURL(home: URL) -> URL {
        home.appendingPathComponent(relativePath)
    }

    /// 讀到了什麼。
    public enum Contents: Equatable, Sendable {
        /// 沒有檔（空檔也算）。
        case missing
        case loaded(PinBoard)
        /// 檔在但讀不到（例如權限）。⚠️ 是「不知道」，不是「沒有釘選」。
        case unreadable
        /// 讀得到但解不開。
        case damaged

        /// 沒讀到內容的三種都是空的；要分辨的呼叫端自己看是哪一種。
        public var board: PinBoard {
            if case .loaded(let board) = self { board } else { PinBoard() }
        }
    }

    /// 純讀，不動檔案。**不丟錯。**
    public static func load(_ url: URL) -> Contents {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            return .missing
        } catch {
            return .unreadable
        }
        if data.isEmpty { return .missing }
        guard let board = try? JSONDecoder().decode(PinBoard.self, from: data) else { return .damaged }
        return .loaded(board)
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
        switch load(url) {
        case .unreadable:        return false
        case .damaged:           guard moveAside(url) else { return false }
        case .missing, .loaded:  break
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
        let files = FileManager.default
        var bad = url.appendingPathExtension("bad")
        // 前一份壞檔不可以蓋掉。`moveItem` 遇到已存在的目的地會失敗。
        if files.fileExists(atPath: bad.path) {
            bad = url.appendingPathExtension("bad-\(UUID().uuidString)")
        }
        guard (try? files.moveItem(at: url, to: bad)) != nil else { return false }
        try? files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: bad.path)
        return true
    }
}
