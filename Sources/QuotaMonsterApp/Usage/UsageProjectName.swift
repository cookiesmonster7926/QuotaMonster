import SwiftUI

/// 左欄：第一行資料夾名（放不下截尾端），撞名的多一行上層路徑（截頭部，留離資料夾最近的那幾層）。
struct UsageNameStack: View {
    let name: String
    let place: String?
    let weight: Font.Weight

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: name)
                .font(.system(size: 12, weight: weight))
                .lineLimit(1)
                .truncationMode(.tail)
            if let place {
                Text(verbatim: place)
                    .font(.system(size: 10))
                    .foregroundStyle(UsageTheme.quiet)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
        }
    }
}

/// 單日卡與頁首：名字後面接淡色的上層路徑，放不下先截上層路徑。字級與名字的顏色由外面給。
struct UsageNameLine: View {
    let name: String
    let place: String?

    /// 上層路徑少於這麼寬就認不出是哪裡，整段不畫。
    private static let leastPlace: CGFloat = 30
    private static let spacing: CGFloat = 5

    var body: some View {
        // 依序試：整條放得下、路徑截短、只剩名字。名字只有在自己就放不下時才截。
        ViewThatFits(in: .horizontal) {
            if let place {
                HStack(alignment: .firstTextBaseline, spacing: Self.spacing) {
                    nameText.fixedSize()
                    placeText(place).fixedSize()
                }
                HStack(alignment: .firstTextBaseline, spacing: Self.spacing) {
                    nameText.fixedSize()
                    placeText(place)
                        .frame(minWidth: Self.leastPlace, idealWidth: Self.leastPlace,
                               maxWidth: .infinity, alignment: .leading)
                }
            }
            nameText
        }
    }

    private var nameText: some View {
        Text(verbatim: name)
            .lineLimit(1)
            .truncationMode(.tail)
    }

    private func placeText(_ place: String) -> some View {
        Text(verbatim: place)
            .foregroundStyle(UsageTheme.quiet)
            .lineLimit(1)
            .truncationMode(.head)
    }
}
