import Testing
@testable import QuotaMonsterCore

@Suite("SessionOrigin —— session 從哪裡開的")
struct SessionOriginTests {

    @Test("短標固定；終端機與不知道不畫標")
    func labels() {
        #expect(SessionOrigin.rex.shortLabel == "Rex")
        #expect(SessionOrigin.herdr.shortLabel == "herdr")
        #expect(SessionOrigin.desktopApp.shortLabel == "App")
        #expect(SessionOrigin.terminal.shortLabel == "")
        #expect(SessionOrigin.unknown.shortLabel == "")
    }
}
