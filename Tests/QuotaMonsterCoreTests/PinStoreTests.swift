import Testing
import Foundation
@testable import QuotaMonsterCore

private typealias F = PinFixtures

/// 只寫暫存目錄。
private func scratch() -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("qm-pins-\(UUID().uuidString)/pins.json")
}

private func mode(_ url: URL) -> Int? {
    (try? FileManager.default.attributesOfItem(atPath: url.path))?[.posixPermissions] as? Int
}

private func sample() -> PinBoard {
    var b = PinBoard()
    #expect(b.pin(F.session("a", start: 0.123, configDir: "/tmp/acct-a")) == nil)
    #expect(b.setAside(F.row("d", headline: F.decide("機密的回覆內文"))) == true)
    return b
}

@Suite("pins.json")
struct PinStoreTests {

    @Test("放在 QuotaMonster 的資料夾")
    func path() {
        #expect(PinStore.defaultURL(home: URL(fileURLWithPath: "/tmp/h")).path
                == "/tmp/h/Library/Application Support/QuotaMonster/pins.json")
    }

    @Test("不存在是空的")
    func missing() {
        #expect(PinStore.load(scratch()) == .missing)
    }

    @Test("存了讀得回來，行程身分不掉精度；權限 0600，覆寫之後也是")
    func roundTrip() throws {
        let url = scratch()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let b = sample()
        #expect(PinStore.save(b, to: url))
        #expect(mode(url) == 0o600)
        #expect(PinStore.load(url) == .loaded(b))
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        #expect(PinStore.save(b, to: url))
        #expect(mode(url) == 0o600)
    }

    @Test("回覆內文不進檔案")
    func noReplyText() throws {
        let url = scratch()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        #expect(PinStore.save(sample(), to: url))
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(text.contains("decide:"))          // 對照：那一筆真的寫進去了
        #expect(!text.contains("機密"))
    }

    @Test("壞掉的：讀的時候不動，存的時候改名成 .bad（0600）",
          arguments: ["{ 壞掉", "[1]", "{\"pins\":3}"])
    func damaged(content: String) throws {
        let url = scratch()
        let dir = url.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(content.utf8).write(to: url)
        #expect(PinStore.load(url) == .damaged)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["pins.json"])
        #expect(PinStore.save(PinBoard(), to: url))
        let bad = url.appendingPathExtension("bad")
        #expect(try String(contentsOf: bad, encoding: .utf8) == content)
        #expect(mode(bad) == 0o600)
        #expect(PinStore.load(url) == .loaded(PinBoard()))
    }

    @Test("存的時候原檔是壞的：先改名再寫")
    func saveKeepsDamaged() throws {
        let url = scratch()
        let dir = url.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("壞掉".utf8).write(to: url)
        #expect(PinStore.save(sample(), to: url))
        #expect(try String(contentsOf: url.appendingPathExtension("bad"), encoding: .utf8) == "壞掉")
        #expect(PinStore.load(url) == .loaded(sample()))
    }

    @Test("空檔是空的，不留 .bad")
    func emptyFile() throws {
        let url = scratch()
        let dir = url.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data().write(to: url)
        #expect(PinStore.load(url) == .missing)
        #expect(!FileManager.default.fileExists(atPath: url.appendingPathExtension("bad").path))
        #expect(PinStore.save(sample(), to: url))
    }

    @Test("讀不到（沒有權限）的檔不覆蓋")
    func unreadable() throws {
        let url = scratch()
        let dir = url.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(PinStore.save(sample(), to: url))
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
        #expect(PinStore.load(url) == .unreadable)
        #expect(!PinStore.save(PinBoard(), to: url))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        #expect(PinStore.load(url) == .loaded(sample()))
    }

    @Test("缺欄位、多欄位照讀；超過 5 個只留前 5 個")
    func lenient() throws {
        let url = scratch()
        let dir = url.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("{\"future\":1}".utf8).write(to: url)
        #expect(PinStore.load(url) == .loaded(PinBoard()))
        #expect(!FileManager.default.fileExists(atPath: url.appendingPathExtension("bad").path))
        let pins = (1...7).map {
            "{\"sessionId\":\"s\($0)\",\"process\":{\"pid\":\($0),\"startedAtMs\":1},"
                + "\"title\":\"示範\",\"project\":\"demo\"}"
        }.joined(separator: ",")
        try Data("{\"pins\":[\(pins)]}".utf8).write(to: url)
        #expect(PinStore.load(url).board.pins.map(\.sessionId) == ["s1", "s2", "s3", "s4", "s5"])
    }
}
