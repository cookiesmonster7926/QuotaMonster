import Testing
import Foundation
@testable import QuotaMonsterCore

@Suite("AccountUsage 的偏好與文案")
struct AccountUsagePrefsTests {

    private func tempURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("qm-acct-prefs-\(UUID().uuidString)")
            .appendingPathComponent("preferences.json")
    }

    private func write(_ text: String) throws -> URL {
        let u = tempURL()
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data(text.utf8).write(to: u)
        return u
    }

    @Test("沒調過：額度報表是開的，磁碟上沒有這兩個鍵")
    func defaults() throws {
        #expect(Preferences.empty.usageReportOn)
        #expect(Preferences.empty.accountNicknames == nil)
        let old = try #require(Preferences.load(try write(#"{"morningHour":9}"#)))
        #expect(old.usageReportOn)
        #expect(old.morningHour == 9)
        let u = tempURL()
        #expect(Preferences.save(old, to: u))
        #expect(try String(contentsOf: u, encoding: .utf8) == #"{"morningHour":9}"#)
    }

    @Test("關掉額度報表、設暱稱，讀得回來")
    func roundTrip() throws {
        var p = Preferences.empty
        p.readsUsageReport = false
        p.accountNicknames = ["default": "甲", ".claude-acct-b": "乙"]
        let u = tempURL()
        #expect(Preferences.save(p, to: u))
        let back = try #require(Preferences.load(u))
        #expect(!back.usageReportOn)
        #expect(back.accountNicknames == ["default": "甲", ".claude-acct-b": "乙"])
    }

    @Test("暱稱：去頭尾空白、空白的等於沒設、上限 24 字")
    func nicknamesAreSanitised() throws {
        let long = String(repeating: "名", count: 30)
        let p = try #require(Preferences.load(try write(
            #"{"accountNicknames":{"default":"  甲  ",".claude-x":"   ",".claude-y":"\#(long)"}}"#)))
        #expect(p.accountNicknames == ["default": "甲", ".claude-y": String(repeating: "名", count: 24)])
        var blank = Preferences.empty
        blank.accountNicknames = ["default": " "]
        #expect(blank.sanitised().accountNicknames == nil)
    }

    @Test("每一種失敗都有自己的中文說法")
    func failureCaptions() {
        let all: [UsageReportFailure] = [.notInstalled, .launchFailed, .timedOut, .exited(2),
                                         .exited(nil), .noReport, .badJSON, .noLimits]
        let texts = all.map(AccountUsageCaption.text(for:))
        #expect(Set(texts).count == all.count)
        for text in texts {
            #expect(text.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) })
        }
        #expect(AccountUsageCaption.text(for: .exited(2)).contains("2"))
    }
}
