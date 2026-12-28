import Foundation

/// 時間軸可用的寬度，單位是點。
public struct BoardPlot: Equatable, Sendable {
    public var width: Double
    /// 一個刻度字多寬。
    public var labelWidth: Double
    /// 兩個刻度字之間至少空多少。
    public var minimumGap: Double

    public init(width: Double, labelWidth: Double, minimumGap: Double = 12) {
        self.width = width
        self.labelWidth = labelWidth
        self.minimumGap = minimumGap
    }
}

/// 分批、起訖、刻度間距。規則跟看板 mod 的 `hooks/lib/timeline.ts` 一致；
/// 共用檔不帶續跑的前幾趟，所以這裡一張一條線。
enum BoardTimeline {

    /// 沒有任何工單在跑的空檔到這麼長（含）就切成另一批。
    static let batchGapMs = 30.0 * 60_000
    static let minuteMs = 60_000.0
    static let dayMs = 86_400_000.0
    /// 1970 到 2100 年以外的時間當壞資料：放不上時間軸，也不拿來算長度。
    static let plausibleMs = 0.0...4_102_444_800_000.0

    struct Span {
        var ticket: BoardTicket
        var start: Double
        /// nil ＝ 不知道。
        var end: Double?
    }

    struct Batch {
        var spans: [Span]
        var start: Double
        /// 批內最晚的已知時刻（不知道結束的那張只算開始那一點）。
        var end: Double
        /// 至少一張知道長度。
        var timed: Bool
    }

    static func end(of ticket: BoardTicket, nowMs: Double) -> Double? {
        if ticket.status == .running {
            return plausibleMs.contains(nowMs) && nowMs > ticket.startMs ? nowMs : ticket.startMs
        }
        guard let end = ticket.endMs, plausibleMs.contains(end), end >= ticket.startMs else {
            return nil
        }
        return end
    }

    /// 最新的批排最前面，批內由早到晚。
    static func batches(_ tickets: [BoardTicket], nowMs: Double) -> [Batch] {
        let spans = tickets
            .filter { plausibleMs.contains($0.startMs) }
            .map { Span(ticket: $0, start: $0.startMs, end: end(of: $0, nowMs: nowMs)) }
            .sorted { ($0.start, $0.ticket.id) < ($1.start, $1.ticket.id) }
        var out: [Batch] = []
        for span in spans {
            let last = span.end ?? span.start
            if let open = out.last, span.start - open.end < batchGapMs {
                out[out.count - 1].spans.append(span)
                out[out.count - 1].end = max(open.end, last)
                out[out.count - 1].timed = open.timed || span.end != nil
            } else {
                out.append(Batch(spans: [span], start: span.start, end: last,
                                 timed: span.end != nil))
            }
        }
        return out.reversed()
    }

    static func lastMoment(_ tickets: [BoardTicket], nowMs: Double) -> Double? {
        batches(tickets, nowMs: nowMs).map(\.end).max()
    }

    private static let steps = [1.0, 5, 10, 30, 60, 120, 180, 360, 720, 1440]

    /// 清單裡最小、而且兩個刻度字隔得開的間距（毫秒）；都不夠就從一天往上加倍。
    /// 寬度放不下一個字、或數字不合理時是 nil（不畫刻度）。
    static func tickStep(spanMs: Double, plot: BoardPlot) -> Double? {
        let need = plot.labelWidth + plot.minimumGap
        guard spanMs > 0, spanMs.isFinite, plot.labelWidth >= 1, plot.minimumGap >= 0,
              plot.width >= need, plot.width <= 100_000 else { return nil }
        func fits(_ step: Double) -> Bool { step / spanMs * plot.width >= need }
        if let step = steps.map({ $0 * minuteMs }).first(where: fits) { return step }
        var step = dayMs
        while !fits(step) { step *= 2 }
        return step
    }
}
