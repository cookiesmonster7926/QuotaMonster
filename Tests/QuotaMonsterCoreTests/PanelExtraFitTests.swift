import Foundation
import Testing
@testable import QuotaMonsterCore

@Suite("面板 —— 放得下才畫的那一段")
struct PanelExtraFitTests {

    @Test("其他各段加上它不超過可用高度才畫；剛好也算放得下")
    func fitsOnlyWithinTheRoom() {
        func draws(_ available: CGFloat?) -> Bool {
            PanelFit.drawsOptional(79, with: [200, 300], into: available)
        }
        #expect(draws(580))
        #expect(draws(579))
        #expect(!draws(578))
        #expect(!draws(0))
    }

    @Test("不知道上限就照畫")
    func unknownRoomDraws() {
        #expect(PanelFit.drawsOptional(79, with: [5_000], into: nil))
    }
}
