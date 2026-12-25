import Testing
import Foundation
@testable import QuotaMonsterApp
@testable import QuotaMonsterCore

/// `ReadingWitness` 有沒有真的接到 `DataStore.refresh()` 上。
///
/// 型別與選擇器各自的測試守不到這條接線：傳空的見證、只餵一部分 payload、
/// 晚一拍才生效，Core 的測試全部照樣綠。
@Suite("DataStore — 親眼看到數字變了，接線")
@MainActor
struct DataStoreWitnessTests {

    /// 假家目錄裡的一份狀態列快取。session、數字、時間全部是編的。
    /// 錨點固定在 3 小時前：沒有見證的話一定是過期。
    func write(_ name: String, percent: Int, modified: Date, start: Date, home: URL) throws {
        let dir = StatusLineCacheReader.defaultDirectory(home: home)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let t = Int(start.timeIntervalSince1970)
        let json = """
        {"session_id":"fake-\(name)",
         "prompt_cache":{"expires_at":\(t - 3 * 3600 + 3600),"ttl":"1h"},
         "rate_limits":{"five_hour":{"used_percentage":\(percent),"resets_at":\(t + 3 * 3600)},
                        "seven_day":{"used_percentage":11,"resets_at":\(t + 3 * 86400)}}}
        """
        let file = dir.appendingPathComponent("fake-\(name).json")
        try Data(json.utf8).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: modified],
                                              ofItemAtPath: file.path)
    }

    @Test("兩拍之間檔名排在後面的那份百分比變了 → 第二拍就採用它，而且不是過期")
    func theSecondRefreshAdoptsTheSessionWhoseNumbersMoved() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("qm-witness-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let start = Date()
        // b 的檔案時間刻意比較舊：見證沒接上時，挑中的不會是它。
        try write("a", percent: 21, modified: start.addingTimeInterval(-10), start: start, home: home)
        try write("b", percent: 33, modified: start.addingTimeInterval(-40), start: start, home: home)

        let store = DataStore(home: home)
        store.refresh()
        #expect(store.usage?.freshness == .expired)   // 前提：只看錨點是過期的

        try write("b", percent: 34, modified: start.addingTimeInterval(-20), start: start, home: home)
        store.refresh()

        let usage = try #require(store.usage)
        #expect(store.usageSource == .statusLine)
        #expect(usage.fiveHour?.percent == 34)
        #expect(usage.freshness != .expired)
        // 年紀是上一拍那份檔的時間（40 秒前），不是這一拍的（20 秒前）。
        #expect(abs(usage.fetchedAt.timeIntervalSince(start) + 40) < 1)
    }
}
