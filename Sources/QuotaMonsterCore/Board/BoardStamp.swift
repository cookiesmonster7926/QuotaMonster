import Foundation

/// 工單頁的時刻、長度、刻度寫法。
struct BoardStamp {
    let calendar: Calendar
    let nowMs: Double
    private let now: Date

    init(calendar: Calendar, now: Date) {
        self.calendar = calendar
        self.now = now
        nowMs = now.timeIntervalSince1970 * 1000
    }

    private func date(_ ms: Double) -> Date { Date(timeIntervalSince1970: ms / 1000) }

    func clock(_ ms: Double) -> String {
        let c = calendar.dateComponents([.hour, .minute], from: date(ms))
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }

    func day(_ ms: Double) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date(ms))
        let short = "\(c.month ?? 0)/\(c.day ?? 0)"
        return calendar.isDate(date(ms), equalTo: now, toGranularity: .year)
            ? short : "\(c.year ?? 0)/\(short)"
    }

    /// 今天寫時刻，昨天加「昨天」，更早寫日期。
    func moment(_ ms: Double) -> String {
        if calendar.isDate(date(ms), inSameDayAs: now) { return clock(ms) }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date(ms), inSameDayAs: yesterday) { return "昨天 \(clock(ms))" }
        return day(ms)
    }

    /// 不到一分鐘寫「不到 1 …」，其餘四捨五入。
    static func duration(_ ms: Double, unit: String) -> String {
        ms < BoardTimeline.minuteMs
            ? "不到 1 \(unit)" : "\(Int((ms / BoardTimeline.minuteMs).rounded())) \(unit)"
    }

    func length(_ batch: BoardTimeline.Batch) -> String {
        guard batch.timed else { return "—" }
        let text = Self.duration(batch.end - batch.start, unit: "分鐘")
        guard batch.spans.contains(where: { $0.end == nil }) else { return text }
        // 下限不到一分鐘等於什麼都沒說
        return batch.end - batch.start < BoardTimeline.minuteMs ? "—" : "至少 \(text)"
    }

    func batch(_ b: BoardTimeline.Batch, callLimit: Double, plot: BoardPlot) -> BoardBatch {
        // 整批擠在一分鐘內時刻度仍以一分鐘為最短
        let span = max(b.end - b.start, BoardTimeline.minuteMs)
        func position(_ ms: Double) -> Double { min(1, max(0, (ms - b.start) / span)) }

        let from = day(b.start), to = day(b.end)
        let dayText: String? = from != to ? "\(from) – \(to)" : from != day(nowMs) ? from : nil
        let first = clock(b.start), last = clock(b.end)

        return BoardBatch(
            id: b.start,
            rangeText: first == last && from == to ? first : "\(first) – \(last)",
            dayText: dayText,
            lengthText: length(b),
            ticks: ticks(start: b.start, span: span, plot: plot),
            lines: b.spans.map { s in
                let t = s.ticket
                let over = t.calls.map { Double($0) > callLimit } ?? false
                let state: BoardLineState = switch t.status {
                case .running: .running
                case .completed: over ? .completedOverLimit : .completed
                case .failed: .failed
                case .unknown: .unknown
                }
                return BoardLine(
                    id: t.id,
                    name: t.isUnnamed ? "（名字不明）" : t.description,
                    state: state,
                    start: position(s.start),
                    end: s.end.map(position),
                    timeText: time(s, dated: dayText != nil),
                    model: Self.modelName(t.model),
                    minutesText: s.end.map { Self.duration($0 - s.start, unit: "分") } ?? "—",
                    calls: t.calls,
                    callsText: t.calls.map(String.init) ?? "—",
                    isOverLimit: over,
                    tokens: t.tokens)
            })
    }

    private func time(_ s: BoardTimeline.Span, dated: Bool) -> String {
        let first = (dated ? "\(day(s.start)) " : "") + clock(s.start)
        // 還在跑的 `end` 是「現在」，不是結束時刻
        guard let end = s.end, s.ticket.status != .running else { return "\(first) 開始" }
        guard day(end) == day(s.start) else { return "\(first) – \(day(end)) \(clock(end))" }
        return clock(end) == clock(s.start) ? first : "\(first) – \(clock(end))"
    }

    /// 刻度對齊本地時間的整數倍；間距到一天以上寫日期。
    private func ticks(start: Double, span: Double, plot: BoardPlot) -> [BoardTick] {
        guard let step = BoardTimeline.tickStep(spanMs: span, plot: plot) else { return [] }
        let offset = Double(calendar.timeZone.secondsFromGMT(for: date(start))) * 1000
        var at = ((start + offset) / step).rounded(.up) * step - offset
        var out: [BoardTick] = []
        // 大到加了間距也不動的時間戳不可以讓這裡跑不完
        while at <= start + span, at + step > at {
            let position = (at - start) / span
            let fits = (1 - position) * plot.width >= plot.labelWidth
            out.append(BoardTick(position: position,
                                 label: fits ? (step >= BoardTimeline.dayMs ? day(at) : clock(at)) : nil))
            at += step
        }
        return out
    }

    static func modelName(_ model: String?) -> String {
        guard let model, !model.isEmpty else { return "—" }
        return switch TokenModelFamily(model: model) {
        case .opus: "Opus"
        case .sonnet: "Sonnet"
        case .haiku: "Haiku"
        case .fable: "Fable"
        case .other: model
        }
    }
}
