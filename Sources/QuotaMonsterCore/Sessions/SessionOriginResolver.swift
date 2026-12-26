/// 判定來源要的證據（不含 Rex 掃描的那一份）：註冊表欄位與父行程鏈。
///
/// 這些對一個活著的行程不會變，所以 `SessionOriginTracker` 每個行程只收一次。
public struct HostEvidence: Equatable, Sendable {
    /// 註冊表的 `entrypoint`。
    public let entrypoint: String?
    /// 父行程鏈上最近的那一層說它跑在哪裡（`RexHosting.classify`）。
    public let hosting: RexHosting
    /// 鏈上走不走得到一個 GUI app（`OwningApplicationResolver`，「跳過去」用的同一支）。
    public let hasOwningApp: Bool

    public init(entrypoint: String?, hosting: RexHosting, hasOwningApp: Bool) {
        self.entrypoint = entrypoint
        self.hosting = hosting
        self.hasOwningApp = hasOwningApp
    }

    /// - Parameter pathOf: 一個行程的執行檔路徑，拿不到回 nil。
    public static func gather(pid: Int32, entrypoint: String?, resolver: OwningApplicationResolver,
                              pathOf: (Int32) -> String?) -> HostEvidence {
        let paths = resolver.ancestors(of: pid).compactMap(pathOf)
        return HostEvidence(entrypoint: entrypoint,
                            hosting: RexHosting.classify(ancestorPaths: paths),
                            hasOwningApp: resolver.owningPid(of: pid) != nil)
    }
}

extension SessionOrigin {
    /// 原生 Claude 桌面 App 寫進註冊表的 `entrypoint`。
    /// 〔實測 2026-12-26，桌面 App 19.56994.1〕終端機是 `cli`、headless 是 `sdk-cli`。
    public static let desktopEntrypoint = "claude-desktop"

    /// 來源的判定只在這裡。由強到弱：Rex 的 pane 對上 → 註冊表說是桌面 App →
    /// 父行程鏈（herdr／Rex／Claude.app）→ 走得到某個 GUI app → 不知道。
    ///
    /// 「終端機」是「走得到一個 app」的意思，VS Code 的內建終端機也算在裡面。
    public static func resolve(hasRexPane: Bool, evidence: HostEvidence) -> SessionOrigin {
        if hasRexPane { return .rex }
        if evidence.entrypoint == desktopEntrypoint { return .desktopApp }
        switch evidence.hosting {
        case .herdr:      return .herdr
        case .rex:        return .rex
        case .desktopApp: return .desktopApp
        case .other:      return evidence.hasOwningApp ? .terminal : .unknown
        }
    }

    /// 「跳過去」要直接啟用的 app。nil ＝ 沿父行程鏈找（`OwningApplicationResolver`）。
    ///
    /// Rex 的 pane 底下是 `claude → shell → login → rex（server）`，沒有一層是 GUI app，
    /// 沿鏈找一定落空，所以直接指名。
    public var activationBundleId: String? {
        self == .rex ? "com.superlogical.rex" : nil
    }
}

/// 「跳過去」按下去要做哪一件事。決定在這裡，App 只照著做。
public enum ActivationPlan: Equatable, Sendable {
    /// 直接啟用這個 bundle id 的 app。
    case bundle(String)
    /// 沿父行程鏈找擁有它的 app（`OwningApplicationResolver`）。
    case ancestorApp
    /// 沒有東西可以叫到前面。
    case nothing

    public static func decide(origin: SessionOrigin, evidence: HostEvidence) -> ActivationPlan {
        if let bundleId = origin.activationBundleId { return .bundle(bundleId) }
        return evidence.hasOwningApp ? .ancestorApp : .nothing
    }

    /// 只拿行程鏈證據判（「跳過去」按下去的當下用）。沒有 Rex 掃描結果，所以
    /// `hasRexPane` 一律 false：Rex 的 session 靠 `hosting` 認。
    public static func decide(evidence: HostEvidence) -> ActivationPlan {
        decide(origin: SessionOrigin.resolve(hasRexPane: false, evidence: evidence),
               evidence: evidence)
    }
}
