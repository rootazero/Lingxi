import AppKit

/// 选中胶囊强调色解析（2026-10-13，spec §11.2-2 / §11.3）。
///
/// N3/N4 证明原生候选窗在系统「多色」强调色模式下采用**客户端 App** 声明的强调色
/// （备忘录为黄色），N1/N2 无自定义强调色的客户端为系统蓝。用户在系统设置里选定
/// 固定强调色时，系统强调色覆盖各 App 的声明。
public enum CandidateAccent {
    /// 纯值规则：显式全局强调色 → 系统；多色模式且客户端声明了强调色 → 客户端；否则系统。
    public static func resolve(systemAccentIsExplicit: Bool, clientAccent: NSColor?, systemAccent: NSColor) -> NSColor {
        if systemAccentIsExplicit { return systemAccent }
        return clientAccent ?? systemAccent
    }
}

/// AppKit 适配：只用公开 API 读取客户端 App bundle 的 `NSAccentColorName` 与其资源目录颜色。
///
/// 只读 Info.plist 与资源目录，不读文档内容、不联网；结果按 bundle id 缓存（App 声明的
/// 强调色在其安装期内不变）。全局是否显式选择强调色读全局偏好 `AppleAccentColor`
/// 是否存在——这是未文档化的系统偏好 key（只读，非私有 API 调用）；读不到按多色处理。
@MainActor
public final class CandidateAccentSource {
    private var cache: [String: NSColor?] = [:]
    private let systemAccentIsExplicit: @MainActor () -> Bool
    private let loadClientAccent: @MainActor (String) -> NSColor?

    public init(
        systemAccentIsExplicit: @escaping @MainActor () -> Bool = CandidateAccentSource.readSystemAccentIsExplicit,
        loadClientAccent: @escaping @MainActor (String) -> NSColor? = CandidateAccentSource.loadAccent(bundleIdentifier:)
    ) {
        self.systemAccentIsExplicit = systemAccentIsExplicit
        self.loadClientAccent = loadClientAccent
    }

    /// 解析当前客户端（bundle id 未知时传 nil）的胶囊强调色。
    public func accent(forClientBundleIdentifier identifier: String?) -> NSColor {
        CandidateAccent.resolve(
            systemAccentIsExplicit: systemAccentIsExplicit(),
            clientAccent: identifier.flatMap(clientAccent),
            systemAccent: .controlAccentColor
        )
    }

    private func clientAccent(_ identifier: String) -> NSColor? {
        if let cached = cache[identifier] { return cached }
        let color = loadClientAccent(identifier)
        cache[identifier] = color
        return color
    }

    /// 公开 API 读取：bundle URL → `NSAccentColorName` → `NSColor(named:bundle:)`。
    public static func loadAccent(bundleIdentifier: String) -> NSColor? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier),
              let bundle = Bundle(url: url),
              let name = bundle.object(forInfoDictionaryKey: "NSAccentColorName") as? String,
              !name.isEmpty else { return nil }
        return NSColor(named: name, bundle: bundle)
    }

    /// 全局偏好中存在 `AppleAccentColor` 即用户选了固定强调色；缺失为「多色」。
    public static func readSystemAccentIsExplicit() -> Bool {
        UserDefaults.standard.object(forKey: "AppleAccentColor") != nil
    }
}
