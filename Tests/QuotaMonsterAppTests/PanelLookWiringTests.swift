import Foundation
import Testing
@testable import QuotaMonsterApp
@testable import QuotaMonsterCore

/// 「可以看」暫時跟「等你」畫在同一塊：少接一行，那幾列就整個從面板上消失。
@Suite("面板 —— 可以看的列畫得到")
@MainActor
struct PanelLookWiringTests {

    @Test("只有可以看的列時：那一塊有這一列、有高度、區標寫可以看")
    func lookRowsAreDrawn() {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("qm-look-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let session = LiveSession(session: ClaudeSession(
            pid: 100, sessionId: "demo-look", cwd: "/tmp/synthetic/demo",
            startedAt: Date(timeIntervalSince1970: 1_000_000), status: .idle))
        let state = PanelListState()
        state.synthetic = [SessionListItem(
            session: session, title: "示範：看一下", tree: nil, context: nil, finish: nil,
            headline: TurnHeadline(kind: .look, text: "示範", turn: .ended), idleSeconds: nil)]
        let model = SessionListModel(store: DataStore(home: home), state: state)

        #expect(model.sections.needsYou.isEmpty && model.sections.look.count == 1)
        let section = MainSection(kind: .needsYou, model: model)
        #expect(section.items.map(\.id) == ["demo-look"])
        #expect(section.title == "可以看")
        #expect(model.lists.needsYou.rowBottoms.count == 1)
    }
}
