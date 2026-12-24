import Foundation
import HostSupport
import LingxiDictionaryStorage

/// 切换失败后回退也没有全部成功：两个原因都要给用户看。
public struct AuxiliaryTableRestoreError: LocalizedError {
    public let cause: any Error
    public let restoreFailures: [any Error]

    public var errorDescription: String? {
        "\(cause.localizedDescription)；恢复原来的辅助码表时又失败："
            + restoreFailures.map(\.localizedDescription).joined(separator: "；")
    }
}

/// 切换选中的码表：先解析新表并用原生解析器检查，再保存设置，最后应用到运行时。
/// 应用失败时回到原来的设置；原设置写不回去时让码表保持卸载。
public enum AuxiliaryTableSwitch {
    @discardableResult
    public static func perform(
        to reference: AuxiliaryTableReference,
        from previous: AuxiliaryCodeSettings,
        library: AuxiliaryTableLibrary,
        bridge: RustHostBridge?,
        inspect: (_ path: String, _ rule: AuxiliaryRule) throws -> Void,
        save: (AuxiliaryCodeSettings) throws -> Void
    ) throws -> AuxiliaryTableLibraryItem {
        var selected = previous
        selected.select(reference)
        let item = try library.saveSelection(reference, inspect: inspect) { item in
            try save(selected)
            return item
        }
        do {
            try bridge?.applyAuxiliaryRuntime(config: AuxiliaryConfig(settings: selected), table: .available(item))
        } catch {
            let failures = restore(previous, library: library, bridge: bridge, save: save)
            guard !failures.isEmpty else { throw error }
            throw AuxiliaryTableRestoreError(cause: error, restoreFailures: failures)
        }
        return item
    }

    /// 返回回退中失败的步骤。
    private static func restore(
        _ previous: AuxiliaryCodeSettings,
        library: AuxiliaryTableLibrary,
        bridge: RustHostBridge?,
        save: (AuxiliaryCodeSettings) throws -> Void
    ) -> [any Error] {
        var failures: [any Error] = []
        do {
            try save(previous)
        } catch {
            failures.append(error)
            // 设置里仍是新表，不能把原表装回去。
            do { try bridge?.unloadAuxiliaryRuntime() } catch { failures.append(error) }
            return failures
        }
        do {
            try bridge?.applyAuxiliaryRuntime(config: AuxiliaryConfig(settings: previous),
                                              table: try library.resolve(stored: previous.storedSelection))
        } catch {
            failures.append(error)
        }
        return failures
    }
}
