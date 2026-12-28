import Testing
import Foundation
@testable import QuotaMonsterCore

/// transcript 的一行 → 一筆用量紀錄。所有資料都是編的。
@Suite("TokenLineParser")
struct TokenLineParserTests {

    static let stamp = "2025-03-04T05:06:07.089Z"

    /// 組一行 assistant 紀錄；傳 nil 的欄位整個不出現。
    static func line(type: String? = "assistant", messageID: String? = "msg_a",
                     requestID: String? = "req_a", timestamp: String? = stamp,
                     cwd: String? = "/tmp/demo/alpha", model: String? = "claude-opus-demo",
                     usage: String? = #"{"input_tokens":3,"cache_creation_input_tokens":5,"cache_read_input_tokens":7,"output_tokens":11}"#
    ) -> Data {
        var message: [String] = []
        if let messageID { message.append(#""id":"\#(messageID)""#) }
        if let model { message.append(#""model":"\#(model)""#) }
        if let usage { message.append(#""usage":\#(usage)"#) }
        var root = [#""message":{\#(message.joined(separator: ","))}"#]
        if let type { root.append(#""type":"\#(type)""#) }
        if let requestID { root.append(#""requestId":"\#(requestID)""#) }
        if let timestamp { root.append(#""timestamp":"\#(timestamp)""#) }
        if let cwd { root.append(#""cwd":"\#(cwd)""#) }
        return Data("{\(root.joined(separator: ","))}".utf8)
    }

    static func skip(_ data: Data) -> TokenSkip? {
        if case .skipped(let why) = TokenLineParser.parse(data, isSubagent: false) { return why }
        return nil
    }

    @Test("完整的一行：每個欄位各自對到")
    func readsEveryField() throws {
        let r = try #require(TokenLineParser.parse(Self.line(), isSubagent: false).record)
        #expect(r.messageID == "msg_a")
        #expect(r.requestID == "req_a")
        // 2025-03-04T05:06:07.089Z
        #expect(r.timestampMillis == 1_741_064_767_089)
        #expect(r.cwd == "/tmp/demo/alpha")
        #expect(r.model == "claude-opus-demo")
        #expect(r.isSubagent == false)
        #expect(r.account == nil)
        #expect(r.counts == TokenCounts(input: 3, cacheCreation: 5, cacheRead: 7, output: 11))
        #expect(r.counts.total == 26)
    }

    @Test("subagent 旗標照呼叫端給的")
    func carriesTheSubagentFlag() throws {
        #expect(try #require(TokenLineParser.parse(Self.line(), isSubagent: true).record).isSubagent)
        #expect(try #require(TokenLineParser.parse(Self.line(), isSubagent: false).record).isSubagent == false)
    }

    @Test("Data 的切片（startIndex 不是 0）也讀得到")
    func readsASlice() throws {
        let whole = Data("前一行\n".utf8) + Self.line()
        let slice = whole[whole.index(after: whole.firstIndex(of: 0x0A)!)...]
        #expect(slice.startIndex != 0)
        #expect(TokenLineParser.parse(slice, isSubagent: false).record?.messageID == "msg_a")
    }

    @Test("不是用量的行：沒有 usage、別種 type、usage 只出現在字串裡")
    func ignoresOtherLines() {
        #expect(Self.skip(Data(#"{"type":"user","message":{"content":"hi"}}"#.utf8)) == .notUsage)
        #expect(Self.skip(Self.line(type: "progress")) == .notUsage)
        #expect(Self.skip(Self.line(type: nil)) == .notUsage)
        #expect(Self.skip(Self.line(usage: nil)) == .notUsage)
        #expect(Self.skip(Self.line(usage: "3")) == .notUsage)
        #expect(Self.skip(Data(#"{"type":"assistant","note":"usage"}"#.utf8)) == .notUsage)
        #expect(Self.skip(Data()) == .notUsage)
    }

    @Test("寫到一半的行")
    func halfWrittenLine() {
        let whole = Self.line()
        #expect(Self.skip(whole.prefix(whole.count - 3)) == .malformed)
    }

    @Test("缺鍵的不計：message.id 或 requestId 缺席、是空字串")
    func needsBothKeys() {
        #expect(Self.skip(Self.line(messageID: nil)) == .missingKey)
        #expect(Self.skip(Self.line(requestID: nil)) == .missingKey)
        #expect(Self.skip(Self.line(messageID: "")) == .missingKey)
        #expect(Self.skip(Self.line(requestID: "")) == .missingKey)
    }

    @Test("<synthetic> 不計，而且算在自己那一類（就算它同時缺 requestId）")
    func syntheticIsItsOwnReason() {
        #expect(Self.skip(Self.line(model: "<synthetic>")) == .synthetic)
        #expect(Self.skip(Self.line(requestID: nil, model: "<synthetic>")) == .synthetic)
    }

    @Test("沒有可解析的 timestamp 不計", arguments: [
        nil, "", "yesterday", "2025-03-04", "2025-03-04T05:06:07.089+08:00",
        "2025-13-04T05:06:07.089Z", "2025-02-29T05:06:07.089Z", "2025-03-00T05:06:07.089Z",
        "2025-03-04T24:06:07.089Z", "2025-03-04T05:60:07.089Z", "2025-03-04T05:06:60.089Z",
        "2025-03-04T05:06:07.Z", "2025-03-04T05:06:07.089", "2025-03-04T05:06:07.089Zx",
        "2025-03-04 05:06:07.089Z", "２025-03-04T05:06:07.089Z",
    ] as [String?])
    func badTimestamps(_ raw: String?) {
        #expect(Self.skip(Self.line(timestamp: raw)) == .badTimestamp)
    }

    @Test("timestamp 換算：與系統的 ISO 8601 解析一致", arguments: [
        "1970-01-01T00:00:00.000Z", "2000-02-29T23:59:59.999Z", "2024-02-29T12:00:00.500Z",
        "2025-01-01T00:00:00.001Z", "2025-12-31T23:59:59.000Z", "2100-03-01T00:00:00.000Z",
    ])
    func timestampMatchesTheSystemParser(_ raw: String) throws {
        let expected = try ResetTimestamp.parse(.iso8601(raw)).timeIntervalSince1970
        let r = try #require(TokenLineParser.parse(Self.line(timestamp: raw), isSubagent: false).record)
        #expect(r.timestampMillis == Int64((expected * 1000).rounded()))
    }

    @Test("時間超出帳本收得下的範圍 ＝ 壞時間戳", arguments: [
        "5138-11-16T09:46:40.000Z", "9999-12-31T23:59:59.999Z",
    ])
    func timestampsBeyondTheLedger(_ raw: String) {
        #expect(Self.skip(Self.line(timestamp: raw)) == .badTimestamp)
    }

    @Test("解析收的最後一毫秒，帳本讀得回來")
    func theLastAcceptedInstantRoundTrips() throws {
        let line = Self.line(timestamp: "5138-11-16T09:46:39.999Z")
        let r = try #require(TokenLineParser.parse(line, isSubagent: false).record)
        #expect(r.timestampMillis == 99_999_999_999_999)
        #expect(TokenLedgerStore.decode(TokenLedgerStore.encode(r).dropLast()) == r)
    }

    @Test("沒有小數秒、或小數超過三位也讀得到")
    func fractionLengths() {
        func millis(_ raw: String) -> Int64? {
            TokenLineParser.parse(Self.line(timestamp: raw), isSubagent: false).record?.timestampMillis
        }
        #expect(millis("1970-01-01T00:00:01Z") == 1000)
        #expect(millis("1970-01-01T00:00:01.5Z") == 1500)
        #expect(millis("1970-01-01T00:00:01.123456Z") == 1123)
    }

    @Test("缺席或 null 的數字是 0")
    func absentNumbersAreZero() throws {
        let r = try #require(TokenLineParser.parse(
            Self.line(usage: #"{"output_tokens":4,"input_tokens":null}"#), isSubagent: false).record)
        #expect(r.counts == TokenCounts(input: 0, cacheCreation: 0, cacheRead: 0, output: 4))
    }

    @Test("壞的數字整筆不收", arguments: [
        "-1", "1.5", "true", "\"5\"", "1000000001", "1e300", "[]", "{}",
    ])
    func badNumbers(_ raw: String) {
        for field in ["input_tokens", "cache_creation_input_tokens",
                      "cache_read_input_tokens", "output_tokens"] {
            #expect(Self.skip(Self.line(usage: #"{"\#(field)":\#(raw)}"#)) == .badNumber,
                    "\(field) = \(raw)")
        }
    }

    @Test("剛好在上限的數字收")
    func theCapItselfIsAccepted() {
        let r = TokenLineParser.parse(Self.line(usage: #"{"output_tokens":1000000000}"#), isSubagent: false)
        #expect(r.record?.counts.output == 1_000_000_000)
    }

    @Test("沒有 cwd、沒有 model 仍然計，欄位是不知道")
    func optionalFieldsStayUnknown() throws {
        let r = try #require(TokenLineParser.parse(Self.line(cwd: nil, model: nil), isSubagent: false).record)
        #expect(r.cwd == nil)
        #expect(r.model == nil)
        let e = try #require(TokenLineParser.parse(Self.line(cwd: "", model: ""), isSubagent: false).record)
        #expect(e.cwd == nil)
        #expect(e.model == nil)
    }
}
