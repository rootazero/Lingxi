// OfficialCloudProvider.swift
//
// 官方云服务供应商的 HTTPS origin 白名单（唯一来源）。
//
// 产品边界：配置仍然一次只选一个供应商（单一 endpoint/model，默认 DeepSeek），
// 本白名单只决定「哪些官方 origin 可以把 key 与请求发出去」，不做多供应商配置、
// 自动切换或负载均衡。`CloudAI` 的 ``CloudL2Configuration`` 与发送门直接复用这里，
// 避免 CloudAI / HostSupport 各写一份 host 常量而漂移。

import Foundation

public enum OfficialCloudProvider {
    /// 受支持的官方供应商主机（小写；匹配时大小写不敏感）。
    public static let allowedHosts: Set<String> = ["api.deepseek.com", "api.minimaxi.com"]
    /// 默认供应商主机（DeepSeek）：新装 / 未显式配置时使用。
    public static let defaultHost = "api.deepseek.com"
    /// 默认供应商的 canonical origin。
    public static var defaultOrigin: String { "https://" + defaultHost }
    /// 展示用主机列表（顺序稳定，便于 UI 文案与测试断言）。
    public static var allowedHostsText: String { allowedHosts.sorted().joined(separator: " / ") }

    /// 主机是否属于允许的官方供应商（大小写不敏感）。
    public static func isAllowedHost(_ host: String) -> Bool {
        allowedHosts.contains(host.lowercased())
    }

    /// 从 endpoint / origin 文本提取 canonical origin（`https://<官方供应商 host>`）。
    ///
    /// 只接受：HTTPS、白名单主机、默认端口（缺省或 443）、无 userinfo / query / fragment。
    /// 任何其它形状（未知主机、近似域名、明文、自定义端口、内嵌凭据）返回 `nil`：
    /// 调用方必须 fail-closed，不能把 key 发往未确认的主机。
    public static func canonicalOrigin(forEndpoint endpoint: String) -> String? {
        let trimmed = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == "https",
              let host = components.host?.lowercased(), !host.isEmpty,
              isAllowedHost(host),
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              components.port == nil || components.port == 443 else {
            return nil
        }
        return "https://" + host
    }

    /// origin 是否属于允许的官方供应商（见 ``canonicalOrigin(forEndpoint:)``）。
    public static func isAllowedOrigin(_ origin: String) -> Bool {
        canonicalOrigin(forEndpoint: origin) != nil
    }
}
