import Foundation

/// 讀看板的共用檔。**只讀**：那個目錄是 mod 的，app 不寫也不刪。
public struct BoardShareReader: Sendable {

    /// mod `share.ts` 的 `shareDir`。
    public static let relativeDirectory = "Library/Application Support/ticket-board/sessions"

    public init() {}

    /// 目錄列不出來（沒裝 mod、沒權限）回 nil，跟「一份都沒有」分開。壞檔跳過。
    public func read(directory: URL) -> [BoardSession]? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path)
        else { return nil }
        return names.sorted().compactMap { name in
            guard let id = BoardSession.sessionId(fromFileName: name),
                  let data = Self.regularFile(directory.appendingPathComponent(name))
            else { return nil }
            return BoardSession.parse(data, fileSessionId: id)
        }
    }

    /// 只讀一般檔：同名的 FIFO 會讓讀取卡住。
    static func regularFile(_ url: URL) -> Data? {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes?[.type] as? FileAttributeType == .typeRegular else { return nil }
        return try? Data(contentsOf: url)
    }
}
