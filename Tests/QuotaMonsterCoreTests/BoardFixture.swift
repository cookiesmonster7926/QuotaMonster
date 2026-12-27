import Foundation
import Testing
@testable import QuotaMonsterCore

/// 看板共用檔的假資料。全部是編的。
enum BoardFixture {
    static let id = "00000000-0000-4000-8000-0000000000a1"
    static let other = "00000000-0000-4000-8000-0000000000b2"
    static let now = Fixture.now
    static let nowMs = Fixture.now.timeIntervalSince1970 * 1000

    /// 一張工單的 JSON 物件。要拿掉一個鍵就傳 `without`。
    static func ticket(_ id: String, _ overrides: [String: Any] = [:],
                       without: [String] = []) -> [String: Any] {
        var t: [String: Any] = [
            "id": id, "description": "工單 \(id)", "type": "general-purpose",
            "model": "sonnet", "status": "completed", "calls": 10, "tokens": 1000,
            "wroteFiles": false, "startTime": nowMs - 60_000,
        ]
        for (k, v) in overrides { t[k] = v }
        for k in without { t.removeValue(forKey: k) }
        return t
    }

    static func file(_ sessionId: String = id, at: Double = nowMs, tickets: [Any],
                     overrides: [String: Any] = [:]) -> Data {
        var f: [String: Any] = [
            "v": 1, "sessionId": sessionId, "at": at,
            "origin": ["project": "alpha", "branch": "feat/demo"],
            "limits": ["calls": 60, "tokens": 200_000],
            "tickets": tickets,
        ]
        for (k, v) in overrides { f[k] = v }
        return try! JSONSerialization.data(withJSONObject: f, options: [.sortedKeys])
    }

    static func session(_ sessionId: String = id, at: Double = nowMs,
                        tickets: [Any]) -> BoardSession {
        if let s = BoardSession.parse(file(sessionId, at: at, tickets: tickets),
                                      fileSessionId: sessionId) { return s }
        Issue.record("假資料解析不出來")
        return BoardSession(sessionId: sessionId, atMs: at, project: nil, branch: nil,
                            callLimit: 60, tokenLimit: 200_000, tickets: [])
    }

    static func temporaryHome() throws -> URL {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("qm-board-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        return home
    }

    static func write(_ data: Data, _ name: String, in dir: URL) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try data.write(to: dir.appendingPathComponent(name))
    }

    static func names(_ dir: URL) -> Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
    }
}
