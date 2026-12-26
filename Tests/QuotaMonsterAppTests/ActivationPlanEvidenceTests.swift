import Testing
@testable import QuotaMonsterCore

/// 「跳過去」按下去走的那一支（`SessionActivator.activate` 只呼叫它）：只有行程鏈證據。
@Suite("ActivationPlan —— 只拿行程鏈證據判")
struct ActivationPlanEvidenceTests {

    @Test("四種 hosting 只有 Rex 直接指名 app", arguments: [true, false])
    func onlyRexNamesABundle(hasOwningApp: Bool) {
        func plan(_ hosting: RexHosting) -> ActivationPlan {
            ActivationPlan.decide(evidence: HostEvidence(entrypoint: nil, hosting: hosting,
                                                         hasOwningApp: hasOwningApp))
        }
        #expect(plan(.rex) == .bundle("com.superlogical.rex"))
        for hosting in [RexHosting.herdr, .desktopApp, .other] {
            #expect(plan(hosting) == (hasOwningApp ? .ancestorApp : .nothing))
        }
    }
}
