// CandidateCoverage.swift
//
// 中文候选对当前 raw composition 的覆盖判定（纯值，可测试）。
//
// 背景：L1 会为前缀返回候选（输入 `app` 时 Rust 可能只给出覆盖 `a` 的候选），
// 这**不**代表整段拼音已经被中文候选占满。英语词表补充只应在「中文候选覆盖了
// 完整当前 raw composition」时让位；前缀候选与英语候选可以共存。
//
// 契约（见 `docs/` 与 FFI 头）：
// - `CandidateItem.keySpan` 以 **raw key units** 计数（不是 displayPinyin 字符数）；
// - `FrameSnapshot.markedText` 可能是 displayPinyin（双拼下长度不可靠），因此不能用它
//   作为首选依据；
// - `preedit` 中未提交（pending / raw）段的原文就是 raw composition keys。
import Foundation

extension FrameSnapshot {
    /// 当前组合的 **raw 查询键**（英语词表查询 / full-span 覆盖 / 英语选择校验的唯一来源）。
    ///
    /// 双拼下 `preedit` 是按键序列（`hcde`），而 ``markedText`` 可能是 `displayPinyin`
    /// （小鹤方案下 `hcde → haode`）。若用 `markedText` 当查询键，`hcde` 会被错误地
    /// 当成 `haode` 去查英语词表，既不是用户真实按键，也会与 Rust 的 raw key 覆盖判定
    /// 口径分叉。因此这里与 ``pendingRawKeyCount`` 同源：
    /// - 优先拼接所有非 `.committed` preedit 段的原文（raw key units）；
    /// - 没有任何此类段时回退 ``markedText``（旧后端 / 无 preedit 的帧）；
    /// - 两者都为空时为空串。
    public var rawComposition: String {
        let pending = preedit.filter { $0.kind != .committed }.map(\.text).joined()
        return pending.isEmpty ? markedText : pending
    }

    /// 当前仍未提交的 raw key 数。
    ///
    /// 优先用所有 pending / raw preedit 段拼接后的 UTF-8 长度（raw composition keys）；
    /// 没有此类段时回退到 ``markedText`` 的 UTF-8 长度。
    /// 两者都为空（没有任何组合信息）时返回 `nil`，表示**无法判定**。
    public var pendingRawKeyCount: Int? {
        let pending = preedit.filter { $0.kind != .committed }
        let rawCount = pending.reduce(0) { $0 + $1.text.utf8.count }
        if rawCount > 0 { return rawCount }
        let markedCount = markedText.utf8.count
        return markedCount > 0 ? markedCount : nil
    }

    /// 中文候选是否覆盖了**完整**当前 raw composition（此时英语补充必须为零）。
    ///
    /// 规则：存在候选、且任一 **非 raw** 候选 `keySpan >= pendingRawKeyCount` 时为 `true`。
    /// `raw` 候选表示引擎尚未把这段按键解析成中文词条；它不能阻止英语词表
    /// 提供同一段 ASCII 的候选。覆盖判定不确定（无 preedit / 无 marked text）时
    /// 保守维持旧行为：有候选即抑制。
    /// 零候选时永远返回 `false`（英语补充本来就有机会出现）。
    public var suppressesEnglishSupplements: Bool {
        guard !candidates.isEmpty else { return false }
        guard let keyCount = pendingRawKeyCount else { return true }
        return candidates.contains {
            $0.kind != .raw && $0.keySpan >= keyCount
        }
    }
}
