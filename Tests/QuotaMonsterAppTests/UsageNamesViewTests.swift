import AppKit
import SwiftUI
import Testing
@testable import QuotaMonsterApp
@testable import QuotaMonsterCore

/// 撞名專案在畫面上怎麼寫：左欄兩行、單日卡與頁首接在後面、放不下時截哪裡。
/// 視窗放在螢幕外；資料是編的。
@Suite("用量頁的同名專案", .serialized)
@MainActor
struct UsageNamesViewTests {

    typealias Host = SettingsPageTests.Host

    static let api = "/demo/work/api"
    static let now = Date(timeIntervalSince1970: 1_773_921_600)

    static func model() -> UsagePageModel {
        var ledger = TokenLedger()
        for (index, cwd) in [api, "/demo/play/api", "/demo/work/solo"].enumerated() {
            ledger.add(TokenRecord(messageID: "msg_\(index)", requestID: "req_\(index)",
                                   timestampMillis: Int64(now.timeIntervalSince1970 * 1000) - 3_600_000,
                                   cwd: cwd, model: "claude-opus-demo", isSubagent: false,
                                   counts: TokenCounts(cacheRead: 30 - index)))
        }
        let model = UsagePageModel()
        model.show(book: UsageBook(ledger: ledger, calendar: UsageDemo.calendar, home: "/demo/home",
                                   projectID: { $0 }),
                   status: .ready, now: now)
        return model
    }

    /// 可及性樹裡某一個屬性的所有值。
    static func texts(_ host: Host, _ key: String) -> [String] {
        var out: [String] = []
        func walk(_ element: Any, _ depth: Int) {
            guard depth < 40, let node = element as? NSObject else { return }
            if node.responds(to: NSSelectorFromString(key)), let text = node.value(forKey: key) as? String {
                out.append(text)
            }
            if node.responds(to: NSSelectorFromString("accessibilityChildren")),
               let children = node.value(forKey: "accessibilityChildren") as? [Any] {
                for child in children { walk(child, depth + 1) }
            }
        }
        walk(host.root, 0)
        return out
    }

    static func height(_ host: Host, _ id: String) -> CGFloat? {
        func walk(_ element: Any, _ depth: Int) -> CGFloat? {
            guard depth < 40, let node = element as? NSObject else { return nil }
            if node.responds(to: NSSelectorFromString("accessibilityIdentifier")),
               node.value(forKey: "accessibilityIdentifier") as? String == id,
               let frame = node.value(forKey: "accessibilityFrame") as? NSValue {
                return frame.rectValue.height
            }
            guard node.responds(to: NSSelectorFromString("accessibilityChildren")),
                  let children = node.value(forKey: "accessibilityChildren") as? [Any] else { return nil }
            return children.lazy.compactMap { walk($0, depth + 1) }.first
        }
        return walk(host.root, 0)
    }

    @Test("左欄與單日卡的停留說明、朗讀、識別都是完整的「name，在 place」")
    func spokenNames() {
        let h = Host(UsagePageView(model: Self.model()), size: NSSize(width: 1200, height: 724))
        defer { h.close() }
        let controls = h.controls
        func label(_ id: String) -> String? { controls.first { $0.id == id }?.label }
        #expect(label("usage.project.api，在 work") == "api，在 work，近 30 天 30 token")
        #expect(label("usage.project.api，在 play") == "api，在 play，近 30 天 29 token")
        #expect(label("usage.project.solo") == "solo，近 30 天 28 token")
        #expect(label("usage.top.api，在 work") == "api，在 work，30 token")
        #expect(label("usage.top.api，在 play") == "api，在 play，29 token")
        #expect(label("usage.top.solo") == "solo，28 token")
        let help = Self.texts(h, "accessibilityHelp")
        #expect(help.contains("api，在 work"), "\(help)")
        #expect(help.contains("api，在 work　30 token（點了看這個專案）"), "\(help)")
    }

    @Test("頁首：看撞名的專案時寫得出它在哪")
    func header() {
        let model = Self.model()
        model.pick(.project(Self.api))
        let h = Host(UsagePageView(model: model), size: NSSize(width: 1200, height: 724))
        defer { h.close() }
        let spoken = Self.texts(h, "accessibilityLabel") + Self.texts(h, "accessibilityValue")
        #expect(spoken.contains { $0.contains("api，在 work") && $0.contains("30 token") }, "\(spoken)")
        let help = Self.texts(h, "accessibilityHelp")
        // 合併成一格後，系統把三行各自的說明接在一起。
        #expect(help.contains { $0.hasPrefix("api，在 work　30 token") }, "\(help)")
    }

    @Test("有上層路徑的列高一行；沒有的列跟全部專案那一列一樣高")
    func rowHeights() throws {
        let h = Host(UsagePageView(model: Self.model()), size: NSSize(width: 1200, height: 724))
        defer { h.close() }
        let all = try #require(Self.height(h, "usage.project.all"))
        let solo = try #require(Self.height(h, "usage.project.solo"))
        let twin = try #require(Self.height(h, "usage.project.api，在 work"))
        #expect(solo == all)
        #expect(twin >= solo + 10, "\(twin) 對 \(solo)")
    }

    // ── 放不下時截哪裡：比圖 ───────────────────────────────────

    /// 畫在 `width` 寬的框裡，回傳左邊 `keep` 點的像素。
    static func pixels(_ view: some View, width: CGFloat, keep: CGFloat? = nil) throws -> [UInt8] {
        let framed = view.frame(width: width, height: 40, alignment: .leading)
            .background(Color.black).environment(\.colorScheme, .dark)
        let host = Host(framed, size: NSSize(width: width, height: 40))
        defer { host.close() }
        let rep = try #require(NSBitmapImageRep(data: try host.picture()))
        let columns = Int((keep ?? width) / width * CGFloat(rep.pixelsWide))
        var out: [UInt8] = []
        for y in 0..<rep.pixelsHigh {
            for x in 0..<columns {
                let color = rep.colorAt(x: x, y: y)
                out.append(UInt8((color?.brightnessComponent ?? 0) * 255))
            }
        }
        return out
    }

    static func stack(_ name: String, _ place: String?) -> UsageNameStack {
        UsageNameStack(name: name, place: place, weight: .regular)
    }

    @Test("左欄的名字截尾端：開頭大半跟沒截時一模一樣")
    func sidebarNameTruncatesAtTheTail() throws {
        let name = "a-demo-folder-name-thirty-char"
        let full = try Self.pixels(Self.stack(name, nil), width: 400, keep: 80)
        let cut = try Self.pixels(Self.stack(name, nil), width: 130, keep: 80)
        #expect(full == cut)
    }

    @Test("左欄的上層路徑截頭部：只差在開頭的兩條畫出來一樣")
    func sidebarPlaceTruncatesAtTheHead() throws {
        let tail = "/demo-kept-copies-of-the-old-clones"
        let one = try Self.pixels(Self.stack("api", "AAAAAAAA" + tail), width: 110)
        let two = try Self.pixels(Self.stack("api", "mmmmmmmm" + tail), width: 110)
        let other = try Self.pixels(Self.stack("api", "mmmmmmmm" + tail + "-x"), width: 110)
        #expect(one == two)
        #expect(one != other)
    }

    @Test("同一行放不下時先截上層路徑，名字一個字都不少")
    func lineKeepsTheName() throws {
        let name = "a-demo-folder-name-thirty-char"
        let alone = NSHostingView(rootView: UsageNameLine(name: name, place: nil)).fittingSize.width
        let width = alone + 30
        let full = try Self.pixels(UsageNameLine(name: name, place: nil), width: width, keep: alone)
        let squeezed = try Self.pixels(
            UsageNameLine(name: name, place: "demo-kept-copies-of-the-old-clones"),
            width: width, keep: alone)
        #expect(full == squeezed)
    }

    @Test("剩下的地方連一小段路徑都放不下：整段不畫，名字不因此被截")
    func lineDropsThePlaceBeforeTheName() throws {
        let name = "a-demo-folder-name-thirty-char"
        let alone = NSHostingView(rootView: UsageNameLine(name: name, place: nil)).fittingSize.width
        let width = alone + 8
        let full = try Self.pixels(UsageNameLine(name: name, place: nil), width: width)
        let squeezed = try Self.pixels(
            UsageNameLine(name: name, place: "demo-kept-copies-of-the-old-clones"), width: width)
        #expect(full == squeezed)
    }

    @Test("放不下整條路徑時畫得出尾端那一段")
    func lineShowsTheEndOfALongPlace() throws {
        let tail = "/demo-kept-copies"
        func line(_ place: String?) throws -> [UInt8] {
            try Self.pixels(UsageNameLine(name: "api", place: place), width: 110)
        }
        let one = try line("AAAAAAAAAAAAAAAA" + tail)
        #expect(one == (try line("mmmmmmmmmmmmmmmm" + tail)))
        #expect(one != (try line(nil)))
    }

    @Test("同一行放得下時上層路徑有畫出來")
    func lineShowsThePlace() throws {
        let bare = try Self.pixels(UsageNameLine(name: "api", place: nil), width: 200)
        let placed = try Self.pixels(UsageNameLine(name: "api", place: "work"), width: 200)
        #expect(bare != placed)
    }
}
