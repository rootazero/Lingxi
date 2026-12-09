import AIHostBridge

internal enum LocalContextInput {
    static func context(_ request: AIL2Request) -> String? {
        let text = (request.payload.context?.segments.map(\.text).joined() ?? "") + request.payload.selected_prefix
        let window = text.unicodeScalars.suffix(64)
        guard window.contains(where: { !$0.properties.isWhitespace }) else { return nil }
        return String(String.UnicodeScalarView(window))
    }
}

internal struct LocalContextTokenizer {
    private let ids: [Unicode.Scalar: Int64]
    private let bos: Int64
    private let unk: Int64

    init(tokens: [String], bos: Int64, unk: Int64) {
        self.bos = bos
        self.unk = unk
        ids = Dictionary(uniqueKeysWithValues: tokens.enumerated().compactMap { index, token in
            token.unicodeScalars.count == 1 ? (token.unicodeScalars.first!, Int64(index)) : nil
        })
    }

    func context(_ text: String) -> [Int64] { [bos] + text.unicodeScalars.map { ids[$0] ?? unk } }

    func candidates(_ texts: [String]) throws -> [[Int64]] {
        try texts.map { text in
            try text.unicodeScalars.map { scalar in
                guard let token = ids[scalar], token != unk else { throw LocalContextModelError.unknownCandidate }
                return token
            }
        }
    }
}
