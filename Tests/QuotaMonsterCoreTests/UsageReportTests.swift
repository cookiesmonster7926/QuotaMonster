import Foundation
import Testing
@testable import QuotaMonsterCore

@Suite("UsageReport —— /usage 的結構化報表")
struct UsageReportTests {

    static func row(_ kind: String, _ percent: String, scope: String = "null", active: Bool = false) -> String {
        #"{"kind":"\#(kind)","group":"g","percent":\#(percent),"resets_at":"2030-01-02T03:04:05+00:00","scope":\#(scope),"severity":"normal","is_active":\#(active)}"#
    }

    /// 真的輸出是一行一個 JSON：init、帶報表的 assistant、result。
    static func stream(limits: String) -> Data {
        Data("""
        {"type":"system","subtype":"init"}
        {"type":"assistant","message":{"content":[]},"usage_report":{"session":{},"rate_limits":{"limits":\(limits)}}}
        {"type":"result","subtype":"success"}

        """.utf8)
    }

    static let fable = #"{"model":{"display_name":"Fable"}}"#
    static let reset = Date(timeIntervalSince1970: 1_893_553_445)

    private func rows(_ limits: [String]) throws -> [UsageReportRow] {
        try UsageReport.parse(Self.stream(limits: "[\(limits.joined(separator: ","))]")).get().rows
    }

    @Test("Ultra：沒有 session 列，有分模型")
    func ultra() throws {
        let got = try rows([Self.row("weekly_all", "41", active: true),
                            Self.row("weekly_scoped", "7", scope: Self.fable)])
        #expect(got == [
            UsageReportRow(kind: .sevenDay, percent: 41, resetsAt: Self.reset, isActive: true),
            UsageReportRow(kind: .scoped(name: "Fable"), percent: 7, resetsAt: Self.reset, isActive: false),
        ])
    }

    @Test("Pro：5 小時與 7 天")
    func pro() throws {
        let got = try rows([Self.row("session", "12"), Self.row("weekly_all", "34")])
        #expect(got.map(\.kind) == [.fiveHour, .sevenDay])
        #expect(got.map(\.percent) == [12, 34])
    }

    @Test("Max：三列都有，照伺服器的順序")
    func maxPlan() throws {
        let got = try rows([Self.row("weekly_scoped", "3", scope: Self.fable),
                            Self.row("session", "1"), Self.row("weekly_all", "2")])
        #expect(got.map(\.kind) == [.scoped(name: "Fable"), .fiveHour, .sevenDay])
    }

    @Test("不認得的 kind 保留並標未知；缺 kind、不是物件的列也不丟")
    func unknownKinds() throws {
        let got = try rows([Self.row("monthly_new", "5"), #"{"percent":6}"#, "7",
                            Self.row("session", "8")])
        #expect(got.map(\.kind) == [.unknown("monthly_new"), .unknown(""), .unknown(""), .fiveHour])
        #expect(got.map(\.percent) == [5, 6, nil, 8])
    }

    @Test("分模型沒給模型名時用 surface 的名字；都沒有就是 nil")
    func scopedNames() throws {
        let got = try rows([
            Self.row("weekly_scoped", "1", scope: #"{"model":null,"surface":{"display_name":"Surf"}}"#),
            Self.row("weekly_scoped", "1"),
            Self.row("weekly_scoped", "1", scope: #"{"model":{"display_name":""}}"#)])
        #expect(got.map(\.kind) == [.scoped(name: "Surf"), .scoped(name: nil), .scoped(name: nil)])
    }

    @Test("percent 缺、null、字串、布林、負數 → 不知道，不是 0", arguments: [
        #"{"kind":"session"}"#,
        #"{"kind":"session","percent":null}"#,
        #"{"kind":"session","percent":"12"}"#,
        #"{"kind":"session","percent":true}"#,
        #"{"kind":"session","percent":-1}"#,
    ])
    func unknownPercent(_ json: String) throws {
        let got = try rows([json])
        #expect(got.count == 1)
        #expect(got.first?.percent == nil)
        #expect(got.first?.resetsAt == nil)
    }

    @Test("percent 非有限值 → 不知道；小數四捨五入；0 是 0；超大值夾到 1000")
    func percentNumbers() {
        #expect(UsageReport.percent(Double.nan as NSNumber) == nil)
        #expect(UsageReport.percent(Double.infinity as NSNumber) == nil)
        #expect(UsageReport.percent(12.6 as NSNumber) == 13)
        #expect(UsageReport.percent(0 as NSNumber) == 0)
        #expect(UsageReport.percent(1 as NSNumber) == 1)
        #expect(UsageReport.percent(1e12 as NSNumber) == 1000)
    }

    @Test("空陣列 ＝ 沒有量表（成功）")
    func emptyLimits() {
        #expect(UsageReport.parse(Self.stream(limits: "[]")) == .success(UsageReport(rows: [])))
    }

    @Test("limits 是 null、不是陣列 → 讀不到，不是空陣列", arguments: ["null", "{}", #""x""#])
    func nullLimits(_ limits: String) {
        #expect(UsageReport.parse(Self.stream(limits: limits)) == .failure(.noLimits))
    }

    @Test("rate_limits 是 null 或沒有 limits 鍵 → 讀不到", arguments: [
        #"{"type":"assistant","usage_report":{"rate_limits":null}}"#,
        #"{"type":"assistant","usage_report":{"rate_limits":{}}}"#,
    ])
    func nullRateLimits(_ line: String) {
        #expect(UsageReport.parse(Data(line.utf8)) == .failure(.noLimits))
    }

    @Test("沒有帶報表的那一行", arguments: [
        "", #"{"type":"assistant","message":{}}"#, #"{"type":"assistant","usage_report":null}"#,
        #"{"type":"user","usage_report":{"rate_limits":{"limits":[]}}}"#,
    ])
    func noReport(_ text: String) {
        #expect(UsageReport.parse(Data(text.utf8)) == .failure(.noReport))
    }

    @Test("壞 JSON 是另一種結果；壞的行不擋住後面好的行")
    func badJSON() throws {
        #expect(UsageReport.parse(Data(#"{"type":"assistant","usage_re"#.utf8)) == .failure(.badJSON))
        var data = Data("not json\n".utf8)
        data.append(Self.stream(limits: "[]"))
        #expect(try UsageReport.parse(data).get().rows == [])
    }

    @Test("子行程的下場：沒起來、逾時、非零結束都不看內容")
    func runOutcomes() {
        func run(_ code: Int32?, timedOut: Bool = false, launchFailed: Bool = false) -> HerdrRun {
            HerdrRun(exitCode: code, stdout: Self.stream(limits: "[]"), stderr: Data(),
                     timedOut: timedOut, launchFailed: launchFailed)
        }
        #expect(UsageReport.outcome(run(nil, launchFailed: true)) == .failure(.launchFailed))
        #expect(UsageReport.outcome(run(0, timedOut: true)) == .failure(.timedOut))
        #expect(UsageReport.outcome(run(1)) == .failure(.exited(1)))
        #expect(UsageReport.outcome(run(nil)) == .failure(.exited(nil)))
        #expect(UsageReport.outcome(run(0)) == .success(UsageReport(rows: [])))
    }
}
