import CoreFoundation
import Foundation
import HostSupport

/// 候选布局方向（spec §3）。
///
/// `rawValue` 是对外契约：它直接作为 `UserDefaults` 中的字符串存储值，
/// 因此必须保持稳定（`horizontal` / `vertical`）。
public enum CandidateOrientation: String, Sendable {
    /// 横排：固定面板宽度，按可用宽度动态装箱。
    case horizontal
    /// 竖排：单列，最多 `verticalVisibleRows` 行可见。
    case vertical
}

/// 候选布局配置的**纯值**快照（spec §3）。
///
/// 设计约束：持久化配置只在初始化器里读取一次，随后所有布局代码只消费
/// 这里归一化后的值类型属性，**绘制期间不再触碰全局 `defaults` / `config.json`**。
/// 方向与宽度读 `UserDefaults`，拼音行读 `config.json`（旧键只在首次迁移时读取）。
/// 读取配置永不触及 Rust FFI（不影响引擎状态）。
public struct CandidateLayoutPreferences: Equatable, Sendable {
    /// `UserDefaults` key：候选方向（`horizontal` / `vertical`）。
    public static let orientationKey = "com.lingxi.inputmethod.candidateOrientation"
    /// `UserDefaults` key：横排固定宽度（logical point）。
    public static let horizontalWidthKey = "com.lingxi.inputmethod.candidateHorizontalWidth"
    /// `UserDefaults` key：面板拼音辅助行（严格 Bool）。
    /// 自 2026-10-18 起仅为旧值迁移来源；事实源是 `config.json` 的 `showPinyinInCandidates`。
    public static let showPinyinKey = "com.lingxi.inputmethod.showPinyinInCandidatePanel"
    /// `config.json` 中的字段名（与 `LingxiConfiguration.showPinyinInCandidates` 一致）。
    public static let showPinyinConfigKey = "showPinyinInCandidates"

    /// 缺失宽度 key 时的默认横排宽度（logical point）。
    public static let defaultHorizontalWidth: Double = 398
    /// 已存非法宽度及显式构造非有限值沿用原有回退，不迁移用户配置。
    private static let invalidHorizontalWidth: Double = 420
    /// 读取时允许的最小宽度。
    public static let minimumHorizontalWidth: Double = 280
    /// 读取时允许的最大宽度。
    public static let maximumHorizontalWidth: Double = 800

    /// 归一化后的方向；非法值回退 `.horizontal`。
    public let orientation: CandidateOrientation
    /// 归一化后的横排宽度，恒在 `280...800` 内。
    public let horizontalWidth: Double
    /// 本次组合是否显示面板拼音辅助行；不影响文档内联 marked text。
    public let showPinyinInPanel: Bool

    /// 显式构造（同样归一化，保证实例不变量）。
    public init(orientation: CandidateOrientation, horizontalWidth: Double, showPinyinInPanel: Bool = false) {
        self.orientation = orientation
        self.horizontalWidth = Self.normalizedWidth(horizontalWidth)
        self.showPinyinInPanel = showPinyinInPanel
    }

    /// 从 `UserDefaults`（方向/宽度）与 `config.json`（拼音行）读取；缺失/非法值使用安全默认值。
    ///
    /// - 方向：缺失或非 `horizontal`/`vertical` 字符串 ⇒ `.horizontal`。
    /// - 宽度：仅缺失 key ⇒ `398`；已存非数值、NaN 或 ±无穷沿用 `420` 回退；有限值钳制到 `280...800`。
    /// - 拼音：只读 `config.json`。首次迁移：config 无该键而 `UserDefaults` 有旧键时读一次、
    ///   写入 config.json、删除旧键；写入失败则保留旧键，下次重试。
    public init(defaults: UserDefaults = .standard,
                configStore: LingxiConfigurationStore = .shared) {
        let orientation = defaults.string(forKey: Self.orientationKey)
            .flatMap(CandidateOrientation.init(rawValue:))
            ?? .horizontal
        let widthObject = defaults.object(forKey: Self.horizontalWidthKey)
        let storedWidth = (widthObject as? NSNumber)?.doubleValue
        self.init(
            orientation: orientation,
            horizontalWidth: widthObject == nil ? Self.defaultHorizontalWidth : (storedWidth ?? Self.invalidHorizontalWidth),
            showPinyinInPanel: Self.resolvedShowPinyinInPanel(defaults: defaults, configStore: configStore)
        )
    }

    /// 写入面板拼音行到 `config.json`（唯一事实源）。
    public static func setShowPinyinInPanel(_ value: Bool,
                                            configStore: LingxiConfigurationStore = .shared) {
        var config = (try? configStore.load()) ?? .default
        config.showPinyinInCandidates = value
        try? configStore.save(config)
    }

    /// 读取 config 值；仅在 config 从未存过该键时，从旧 `UserDefaults` 键迁移一次。
    private static func resolvedShowPinyinInPanel(defaults: UserDefaults,
                                                  configStore: LingxiConfigurationStore) -> Bool {
        let config = (try? configStore.load()) ?? .default
        guard !configStore.hasStoredValue(forKey: showPinyinConfigKey) else {
            return config.showPinyinInCandidates
        }
        guard let legacyObject = defaults.object(forKey: showPinyinKey) else {
            return config.showPinyinInCandidates
        }
        let migrated = strictBool(legacyObject)
        var next = config
        next.showPinyinInCandidates = migrated
        do {
            try configStore.save(next)
            defaults.removeObject(forKey: showPinyinKey)
        } catch {
            // 写入失败保留旧键，下次读取重试；本次仍按迁移值显示。
        }
        return migrated
    }

    /// Swift `as? Bool` 会接受 NSNumber(1)；先核对 CF 类型身份才能严格区分。
    public static func strictBool(_ object: Any?) -> Bool {
        guard let number = object as? NSNumber,
              CFGetTypeID(number) == CFBooleanGetTypeID() else { return false }
        return number.boolValue
    }

    private static func normalizedWidth(_ raw: Double) -> Double {
        guard raw.isFinite else { return invalidHorizontalWidth }
        return min(max(raw, minimumHorizontalWidth), maximumHorizontalWidth)
    }
}

/// 参与布局的单个候选（spec §4）。
///
/// `width` 由上层（Task 4 的 AppKit 文本测量）预先量好；本类型只承载值，
/// 不含任何测量或截断逻辑。`text` 仅用于渲染与省略，布局算法不依据它排序。
public struct CandidateLayoutItem: Equatable, Sendable {
    /// 候选的**绝对**下标（Rust 帧 `windowStart + i` 的唯一真相）。
    public let absoluteIndex: UInt32
    /// 候选文本。
    public let text: String
    /// 已测量的候选宽度（logical point）。
    public let width: Double

    /// 原候选覆盖的按键数；布局不改写词条身份。
    public let keySpan: Int

    public init(absoluteIndex: UInt32, text: String, width: Double, keySpan: Int = 0) {
        self.absoluteIndex = absoluteIndex
        self.text = text
        self.width = width
        self.keySpan = keySpan
    }
}

/// 候选布局的**纯函数**计算（spec §4）。
///
/// 无副作用、不依赖 AppKit、不读 `UserDefaults`；绝不排序、合并或生成候选，
/// 只按输入顺序与绝对下标输出视图层需要的分组/窗口。文本测量与 AppKit 截断
/// 由 Task 4 负责。
public enum CandidateLayoutEngine {
    /// Swift 一次切片/视口的候选容量，不是单行容量。
    public static let maximumCandidateWindow = 45
    public static let maximumLocalColumns = 8

    /// 同一组水平边界用于收起首行和展开后的每一行，坐标相对于正文起点。
    static func columnFrames(items: [CandidateLayoutItem], availableWidth: Double, spacing: Double) -> [CGRect] {
        guard !items.isEmpty else { return [] }
        let equalWidth = (availableWidth - spacing * Double(items.count - 1)) / Double(items.count)
        let uniform = items.allSatisfy { $0.width <= equalWidth }
        var left = 0.0
        return items.map { item in
            let width = min(uniform ? equalWidth : item.width, max(0, availableWidth - left))
            let frame = CGRect(x: left, y: 0, width: width, height: 0)
            left += width + spacing
            return frame
        }
    }

    /// 数字键 1–9 对应行内序号；宽度仍可让一行更早结束。
    public static let maximumCandidatesPerRow = 9
    /// 横排收起行数。
    public static let collapsedRows = 1
    /// 横排展开行数。
    public static let expandedRows = 5
    /// 竖排可见行数。
    public static let verticalVisibleRows = 9

    /// 横排装箱：按输入顺序把候选放入行，直到加入下一个候选会超过 `availableWidth`。
    ///
    /// 规则：
    /// - 每行的宽度 = 各候选测量宽度之和 + 相邻候选间的 `spacing`；
    /// - 加入后超过可用宽度或行内已有 9 项时换行，未满 9 项时恰好等宽允许同放；
    /// - 单个候选本身宽于可用宽度时仍独占一行（由 Task 4 尾部省略），不会被丢弃；
    /// - 最多返回 `rowLimit` 行，超出的候选不显示；
    /// - 返回值为各候选的**绝对下标**，顺序与输入一致、不重复。
    ///
    /// - Parameters:
    ///   - items: 已测量的候选（顺序即显示顺序）。
    ///   - availableWidth: 内容区可用宽度（负值按 0 处理）。
    ///   - rowLimit: 最大行数（非正返回空）。
    ///   - spacing: 候选水平间距（负值按 0 处理）。
    public static func horizontalRows(
        items: [CandidateLayoutItem],
        availableWidth: Double,
        rowLimit: Int,
        spacing: Double
    ) -> [[UInt32]] {
        guard rowLimit > 0, !items.isEmpty else { return [] }
        // 非有限测量值（NaN / ±∞）一律安全化为 0，避免 NaN 传播到布局。
        let maxWidth = availableWidth.isFinite ? max(availableWidth, 0) : 0
        let gap = spacing.isFinite ? max(spacing, 0) : 0

        var rows: [[UInt32]] = []
        var currentRow: [UInt32] = []
        var currentWidth = 0.0

        for item in items {
            let itemWidth = item.width.isFinite ? max(item.width, 0) : 0
            let projected = currentRow.isEmpty ? itemWidth : currentWidth + gap + itemWidth
            if startsNewHorizontalRow(count: currentRow.count, width: currentWidth, itemWidth: itemWidth,
                                      availableWidth: maxWidth, spacing: gap) {
                rows.append(currentRow)
                if rows.count >= rowLimit { return rows }
                currentRow = [item.absoluteIndex]
                currentWidth = itemWidth
            } else {
                currentRow.append(item.absoluteIndex)
                currentWidth = projected
            }
        }

        if !currentRow.isEmpty && rows.count < rowLimit {
            rows.append(currentRow)
        }
        return rows
    }

    /// 全量参考与跨批次行链共用同一个前向 greedy 断行条件。
    static func startsNewHorizontalRow(count: Int, width: Double, itemWidth: Double,
                                       availableWidth: Double, spacing: Double) -> Bool {
        count > 0 && (count >= maximumCandidatesPerRow || width + spacing + itemWidth > availableWidth)
    }

    /// 宽度比较的舍入容差（logical point）：`max(1e-9, 量级 × ulpOfOne × 64)`。
    ///
    /// 只吸收不同求和次序/等价表达式带来的若干 ulp 差；面板宽度 ≤ 800pt 时恒为 1e-9，
    /// 远小于任何可测量的文本宽度差，因此不会放行真正超宽的行或单元格。
    static func widthTolerance(_ magnitude: Double) -> Double {
        let scale = magnitude.isFinite ? abs(magnitude) : 0
        return max(1e-9, scale * Double.ulpOfOne * 64)
    }

    /// 两个有限宽度在舍入容差内视为同一布局度量。
    static func widthsMatch(_ lhs: Double, _ rhs: Double) -> Bool {
        guard lhs.isFinite, rhs.isFinite else { return false }
        return abs(lhs - rhs) <= widthTolerance(max(abs(lhs), abs(rhs)))
    }

    /// 竖排可见窗口：返回包含高亮 `start` 的连续候选绝对下标，最多 `limit` 个。
    ///
    /// - `start` 是**绝对**高亮下标；视口跟随它滚动，并钳制在候选列表边界内，
    ///   因此窗口总是连续、不越界，且（当 `start` 位于列表内时）包含 `start`。
    /// - `start` 落在列表之前 ⇒ 从首个候选开始；落在列表之后 ⇒ 取末尾窗口。
    ///
    /// - Parameters:
    ///   - items: 当前 FFI 帧的候选（顺序即绝对顺序）。
    ///   - start: 高亮的绝对下标。
    ///   - limit: 最多可见行数（非正或空列表返回空）。
    public static func verticalWindow(
        items: [CandidateLayoutItem],
        start: UInt32,
        limit: Int
    ) -> [UInt32] {
        guard limit > 0, !items.isEmpty else { return [] }
        let count = items.count
        let effectiveLimit = min(limit, count)

        let position: Int
        if let exact = items.firstIndex(where: { $0.absoluteIndex == start }) {
            position = exact
        } else if start < items[0].absoluteIndex {
            position = 0
        } else {
            position = count - 1
        }

        let maxOffset = count - effectiveLimit
        let offset = min(max(position - effectiveLimit + 1, 0), maxOffset)
        return items[offset..<(offset + effectiveLimit)].map { $0.absoluteIndex }
    }
}
