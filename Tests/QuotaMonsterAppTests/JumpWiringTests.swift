import AppKit
import SwiftUI
import Testing
@testable import QuotaMonsterApp
@testable import QuotaMonsterCore

/// 「跳過去」的接線與叫不到 app 時的提醒卡。⚠️ `SessionActivator.jumper` 一律換成替身、
/// 啟用那一步用假的閉包：不叫任何 app、不跑 rex。提醒卡只建不放上螢幕。
@Suite("跳過去 —— 接線與失敗", .serialized)
@MainActor
struct JumpWiringTests {

    final class Log { var pids: [Int32] = [] }

    private func jumper(_ log: Log, activated: Bool) -> RexJumper {
        RexJumper(
            enabled: { false },
            bringForward: { log.pids.append($0); return .init(activated: activated, isRex: false) },
            find: { nil }, scan: { _, _ in .missed(.timedOut) },
            run: { _, _, _ in
                HerdrRun(exitCode: 1, stdout: Data(), stderr: Data(), timedOut: false,
                         launchFailed: false)
            },
            deadline: 1)
    }

    private let session = WaitingSession(
        sessionId: "sample-1", pid: 4_242, project: "sample", name: "sample-a1",
        waitingFor: .inputNeeded, since: Date(timeIntervalSince1970: 1_000),
        cwd: "/tmp/demo/sample", episode: "e1")

    private var content: AlertContent {
        AlertContent(primary: session, coalesced: false, context: nil,
                     now: Date(timeIntervalSince1970: 1_060))
    }

    /// 只建好、排好版，不放上螢幕。
    @discardableResult
    private func prepare(_ controller: AlertPanelController) -> NSPanel {
        let panel = controller.prepare(content)
        panel.animationBehavior = .none
        return panel
    }

    @Test("提醒卡的「跳過去」接到 SessionActivator")
    func presenterActivates() {
        let log = Log()
        let saved = SessionActivator.jumper
        defer { SessionActivator.jumper = saved }
        SessionActivator.jumper = jumper(log, activated: true)
        let presenter = NotificationPresenter(anchor: { nil })
        presenter.panel.jump(session)
        #expect(log.pids == [4_242])
    }

    @Test("叫到了：卡片收掉")
    func successDismisses() throws {
        let log = Log()
        let saved = SessionActivator.jumper
        defer { SessionActivator.jumper = saved }
        SessionActivator.jumper = jumper(log, activated: true)
        let controller = NotificationPresenter(anchor: { nil }).panel
        prepare(controller)
        let generation = controller.showGeneration
        try #require(controller.hosting).rootView.onJump(session)
        #expect(log.pids == [4_242])
        #expect(controller.showGeneration == generation + 1, "立即拆掉")
        #expect(controller.content?.jumpFailed == false)
    }

    @Test("叫不到任何 app：卡片不收、多一行原因、頂緣不動")
    func failureKeepsTheCard() throws {
        let log = Log()
        let saved = SessionActivator.jumper
        defer { SessionActivator.jumper = saved }
        SessionActivator.jumper = jumper(log, activated: false)
        let controller = NotificationPresenter(anchor: { nil }).panel
        let panel = prepare(controller)
        let before = panel.frame
        let generation = controller.showGeneration
        try #require(controller.hosting).rootView.onJump(session)
        #expect(log.pids == [4_242])
        #expect(controller.showGeneration == generation, "不可以收掉")
        #expect(controller.content?.jumpFailed == true)
        #expect(controller.hosting?.rootView.content.jumpFailed == true)
        #expect(panel.frame.height > before.height, "原因那一行要有自己的位置")
        #expect(panel.frame.maxY == before.maxY)
        #expect(panel.frame.width == before.width)
        #expect(!panel.isVisible)
        ScreenGuard.check()

        // 換一則內容就清掉。
        prepare(controller)
        #expect(controller.content?.jumpFailed == false)
        #expect(panel.frame.height == before.height)
    }

    // ── 叫到前面那一步 ─────────────────────────────────────────

    @Test("只有 Rex 的 session 才標成 isRex；啟用成不成照實回",
          arguments: [(RexHosting.rex, true), (.other, false), (.herdr, false)])
    func bringToFrontMarksRex(hosting: RexHosting, isRex: Bool) {
        for raised in [true, false] {
            var plans: [ActivationPlan] = []
            let front = SessionActivator.bringToFront(
                pid: 4_242,
                evidence: { _ in HostEvidence(entrypoint: nil, hosting: hosting, hasOwningApp: true) },
                raise: { plan, _ in plans.append(plan); return raised })
            #expect(front == RexJumper.Front(activated: raised, isRex: isRex))
            #expect(plans == [isRex ? .bundle("com.superlogical.rex") : .ancestorApp])
        }
    }
}
