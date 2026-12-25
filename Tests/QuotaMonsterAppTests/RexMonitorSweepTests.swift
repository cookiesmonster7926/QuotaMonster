import Foundation
import Testing
@testable import QuotaMonsterApp

/// 兩支 `sweepScratch` 會刪檔。假家目錄裡放一舊一新兩個資料夾，只准舊的不見。
@Suite("暫存資料夾的清理 —— 只刪超過時限的")
struct RexMonitorSweepTests {

    private func sweep(root: (URL) -> URL, _ run: (URL) -> Void) throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("qm-sweep-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: home) }
        for (name, age) in [("old", 3600.0), ("new", 0.0)] {
            let dir = root(home).appendingPathComponent(name)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-age)],
                                 ofItemAtPath: dir.path)
        }
        run(home)
        #expect(try fm.contentsOfDirectory(atPath: root(home).path) == ["new"])
    }

    @Test("rex/")
    func rex() throws {
        try sweep(root: RexMonitor.scratchRoot) { RexMonitor.sweepScratch(home: $0, olderThan: 60) }
    }

    @Test("herdr/")
    @MainActor
    func herdr() throws {
        try sweep(root: RemoteMonitor.scratchRoot) {
            RemoteMonitor.sweepScratch(home: $0, olderThan: 60)
        }
    }
}
