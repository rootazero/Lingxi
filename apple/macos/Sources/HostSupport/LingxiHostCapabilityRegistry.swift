import Foundation

// Lingxi L3 cooperating-host capability registry.
//
// 机构宿主（进程内集成，直接持有 AppKit NSTextView 或等价宿主）通过本注册表把
// 一个 `LingxiL3HostCapability` 绑定到它提供给输入法的 client 对象上。输入控制器
// 只在解析出「当前 client 显式注册了 cooperating capability」时才开启 L3 写入
// admission；普通 IMK 客户端（未注册）一律 fail-closed。
//
// 关键约束：
//   - 注册键是 client 对象的稳定身份（`ObjectIdentifier`），不跨进程传输；
//     机构宿主必须注册与它实际提供给输入法的那一个 client 对象一致的键。
//   - 本注册表只存在于进程内，绝不把 capability、document identity、revision、
//     proof 发出设备。
//   - 未注册 / 反注册 / 键不匹配 = unavailable，引擎保持 L1 + 已授权 L2。

@MainActor
public final class LingxiL3HostCapabilityRegistry {
    public static let shared = LingxiL3HostCapabilityRegistry()

    private struct Entry {
        weak var client: AnyObject?
        let capability: any LingxiL3HostCapability
    }
    private var entries: [ObjectIdentifier: Entry] = [:]

    public init() {}

    /// 把 capability 绑定到机构宿主提供的 client 对象。重复注册同一 client 会覆盖。
    public func register(_ capability: any LingxiL3HostCapability, for client: AnyObject) {
        entries = entries.filter { $0.value.client != nil }
        entries[ObjectIdentifier(client)] = Entry(client: client, capability: capability)
    }

    /// 撤销绑定；client 释放或宿主退出前应调用，避免残留。
    public func unregister(for client: AnyObject) {
        entries.removeValue(forKey: ObjectIdentifier(client))
    }

    /// 解析某 client 是否显式提供 cooperating capability；未注册返回 nil（fail-closed）。
    public func capability(for client: AnyObject?) -> (any LingxiL3HostCapability)? {
        guard let client else { return nil }
        let key = ObjectIdentifier(client)
        guard let entry = entries[key], entry.client === client else {
            entries.removeValue(forKey: key)
            return nil
        }
        return entry.capability
    }

    /// 测试 / 宿主进程退出时清空。
    public func removeAll() {
        entries.removeAll()
    }
}
