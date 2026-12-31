import Foundation

extension CloudEndpoint {
    public enum Preset: String, Sendable {
        case deepSeek = "api.deepseek.com"
        case miniMax = "api.minimaxi.com"
    }

    public var preset: Preset? { Preset(rawValue: completionsURL.host?.lowercased() ?? "") }

    public static func unwrapJSONFence(_ content: String) -> String {
        let text = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("```"), text.hasSuffix("```"),
              !text.contains(where: { $0.isNewline && $0 != "\n" && $0 != "\r\n" }),
              let first = text.firstIndex(where: \.isNewline),
              let last = text.lastIndex(where: \.isNewline), first < last,
              ["```", "```json"].contains(String(text[..<first])),
              text[text.index(after: last)...] == "```" else { return content }
        return String(text[text.index(after: first)..<last]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Only settings actions use this request. It has no access to consent or user text.
public enum CloudServiceCheck: Sendable {
    case models, connection

    public enum Failure: Error, Equatable, Sendable {
        case address, key, model, unavailableList, notFound, limited, timeout, malformed, oversized, network

        public var message: String {
            switch self {
            case .address: "请检查服务地址。"
            case .key: "请核对当前地址的密钥及访问权限。"
            case .model: "请填写模型 ID。"
            case .unavailableList: "无法获取模型列表，请直接手填模型 ID。"
            case .notFound: "未找到聊天接口或模型，请核对地址和模型 ID。"
            case .limited: "请求过于频繁，请稍后再试。"
            case .timeout: "请求超时，请检查网络后重试。"
            case .malformed: "响应格式不符，请确认支持 Chat Completions。"
            case .oversized: "响应过长，请检查服务设置。"
            case .network: "请求失败，请检查网络和服务地址。"
            }
        }
    }

    public var maximumBytes: Int { self == .models ? 4 * 1024 * 1024 : 64 * 1024 }
    public typealias Response = (ids: [String], autoFill: Bool)
    public static let success = "已收到聊天内容，尚未验证候选质量。"

    public func request(endpoint: CloudEndpoint, model: String, key: String) throws -> URLRequest {
        guard let url = self == .models ? endpoint.modelsURL : endpoint.completionsURL else { throw Failure.unavailableList }
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, key.rangeOfCharacter(from: .controlCharacters) == nil else { throw Failure.key }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        if self == .connection {
            let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !model.isEmpty else { throw Failure.model }
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: [
                "model": model, "messages": [["role": "user", "content": "Reply OK"]], "stream": false
            ])
        }
        return request
    }

    public func failure(status: Int) -> Failure {
        switch status {
        case 401, 403: .key
        case 404: self == .models ? .unavailableList : .notFound
        case 408, 504: .timeout
        case 429: .limited
        default: .network
        }
    }

    public func decode(_ data: Data, request: URLRequest, maximumModelBytes: Int) throws -> Response {
        guard data.count <= maximumBytes else { throw Failure.oversized }
        let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        if self == .models {
            guard let items = root?["data"] as? [Any],
                  let header = request.value(forHTTPHeaderField: "Authorization"), header.hasPrefix("Bearer ") else {
                throw Failure.unavailableList
            }
            let key = String(header.dropFirst(7))
            var seen = Set<String>()
            let ids = items.compactMap { item -> String? in
                guard let raw = (item as? [String: Any])?["id"] as? String,
                      raw.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
                let id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !id.isEmpty, id.utf8.count <= maximumModelBytes, id != key,
                      !(key.utf8.count >= 16 && id.contains(key)), seen.insert(id).inserted else { return nil }
                return id
            }
            guard !ids.isEmpty else { throw Failure.unavailableList }
            return (ids, items.count == 1)
        }
        guard let choices = root?["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let content = message["content"] as? String,
              !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure.malformed }
        return ([], false)
    }
}
