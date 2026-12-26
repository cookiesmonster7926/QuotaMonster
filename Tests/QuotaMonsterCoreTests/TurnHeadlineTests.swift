import Testing
import Foundation
@testable import QuotaMonsterCore

@Suite("TurnHeadline —— 回覆第一行的「需要你」標記")
struct TurnHeadlineTests {

    @Test("三種開頭各一")
    func threeKinds() {
        #expect(TurnHeadline.parse("需要你決定：要不要換字型")
                == TurnHeadline(kind: .decide, text: "要不要換字型"))
        #expect(TurnHeadline.parse("需要你看：樣張在桌面")
                == TurnHeadline(kind: .look, text: "樣張在桌面"))
        #expect(TurnHeadline.parse("不需要你：背景還在跑測試")
                == TurnHeadline(kind: .noNeed, text: "背景還在跑測試"))
    }

    @Test("全形與半形冒號都認，內文去頭尾空白")
    func bothColons() {
        #expect(TurnHeadline.parse("需要你看:  a.txt  ")
                == TurnHeadline(kind: .look, text: "a.txt"))
        #expect(TurnHeadline.parse("需要你看： a.txt　")
                == TurnHeadline(kind: .look, text: "a.txt"))
    }

    @Test("開頭的空白、引用符號與粗體記號不影響判斷，也不留在內文裡",
          arguments: [
            "  需要你看：a.txt",
            "> 需要你看：a.txt",
            "**需要你看**：a.txt",
            "**需要你看：**a.txt",
            "**需要你看：** a.txt",
            "**需要你看：a.txt**",
            "> **需要你看**: a.txt",
          ])
    func markdownPrefix(line: String) {
        #expect(TurnHeadline.parse(line) == TurnHeadline(kind: .look, text: "a.txt"))
    }

    @Test("內文自己的粗體不動")
    func innerBoldKept() {
        #expect(TurnHeadline.parse("需要你決定：**甲**或乙")?.text == "**甲**或乙")
    }

    @Test("只取第一行")
    func firstLineOnly() {
        #expect(TurnHeadline.parse("需要你看：a.txt\n後面的說明")?.text == "a.txt")
        #expect(TurnHeadline.parse("好的\n需要你看：a.txt") == nil)
    }

    @Test("不認得的開頭是「不知道」，不猜",
          arguments: [
            "",
            "好的，我做完了",
            "需要你決定要不要換字型",
            "需要你：看一下",
            "不需要你看：a",
            "總結：需要你看：a",
            "- 需要你看：a",
            "Need you: a",
          ])
    func unknown(line: String) {
        #expect(TurnHeadline.parse(line) == nil)
    }

    @Test("冒號後面沒有東西 → nil",
          arguments: ["需要你看：", "需要你決定:   ", "**不需要你**：", "**需要你看：**"])
    func emptyBody(line: String) {
        #expect(TurnHeadline.parse(line) == nil)
    }
}
