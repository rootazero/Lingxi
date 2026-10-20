import AIHostBridge
import Foundation

/// Provider 提示词与严格解析：解析失败即 Failure，绝不猜测补全。
///
/// Task 8：本地端侧模型（Apple Foundation Models）走 `rank(_:)` / `continuation(_:)`
/// 两条自然语言指令；输入严格限定在请求里提供的 `snapshot.candidates` / `context`，
/// 不允许自由联想、不使用模型自报 confidence 作本地证据。Cloud L2 不走
/// `AIProviderPrompt`（其 prompt 已被 `CloudL2RequestBody` JSON 约束为
/// 「仅操作给定候选 + 严格 JSON」），见 `CloudLanguageModelProvider.buildBody`。
enum AIProviderPrompt {
    struct Text: Sendable {
        let instructions: String
        let body: String
    }

    /// 续写 suffix 上限（契约 §5.4：≤4096 UTF-8 bytes）。
    static let suffixBytes = 4096

    static func rank(_ request: AIRankProviderRequest) -> Text {
        let numbered = request.snapshot.candidates.enumerated()
            .map { "\($0.offset + 1). \($0.element.text)" }
            .joined(separator: "\n")
        let body = """
        上文：\(contextText(request.context))
        拼音：\(request.snapshot.phonetic)
        候选：
        \(numbered)
        """
        return Text(
            instructions: "你是中文输入法候选重排器。按上文语境把全部候选从最可能到最不可能排序，"
                + "只输出用英文逗号分隔的全部候选序号，每个序号恰好一次，不输出其他文字。",
            body: body
        )
    }

    static func continuation(_ request: AIContinuationProviderRequest) -> Text {
        let body = """
        上文：\(contextText(request.context))
        正在输入：\(request.anchor.expected_commit)
        """
        return Text(
            instructions: "你是中文输入法续写助手。根据上文与正在输入的文字，给出紧接其后的简短续写。"
                + "只输出续写部分，不重复已输入文字，不加引号或解释。",
            body: body
        )
    }

    /// 解析 1 基序号的完整排列；缺失、重复、越界或夹杂文字一律 `nil`。返回 0 基下标。
    static func parsePermutation(_ reply: String, count: Int) -> [Int]? {
        guard count > 0 else { return nil }
        let tokens = reply.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: ",", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard tokens.count == count else { return nil }
        var seen = Set<Int>()
        var order: [Int] = []
        for token in tokens {
            guard Self.isDecimalIndex(token), let value = Int(token), (1...count).contains(value),
                  seen.insert(value).inserted
            else { return nil }
            order.append(value - 1)
        }
        return order
    }

    /// 只接受无符号、无前导零的 ASCII 十进制序号（拒绝 `+1`、`01`）。
    private static func isDecimalIndex(_ token: String) -> Bool {
        guard let first = token.first, first != "0" else { return false }
        return token.allSatisfy { $0.isASCII && $0.isNumber }
    }

    /// 续写 suffix：去首尾空白，非空且 ≤4096 UTF-8 bytes，否则 `nil`。
    static func parseSuffix(_ reply: String) -> String? {
        let suffix = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !suffix.isEmpty, suffix.utf8.count <= suffixBytes else { return nil }
        return suffix
    }

    private static func contextText(_ context: AIContextRecord) -> String {
        context.segments.map(\.text).joined()
    }
}
