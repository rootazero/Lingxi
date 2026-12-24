import Foundation
import LingxiDictionaryStorage

/// Update service failures a user can act on. The descriptions are for logs.
enum DictionaryServiceError: LocalizedError {
    case notConfigured, unreadableResponse, installedUnreadable, notInstalled, requiredFileDamaged
    case withdrawn, preparedOutdated
    case http(Int, retryAfter: TimeInterval?)
    case inUse(String), notOptional(String)

    var errorDescription: String? { "Dictionary update service: \(self)" }
}

/// The one place that turns dictionary errors into text for the user. Paths and URLs never appear in it.
public enum DictionaryUserMessage {
    static let damaged = "文件已损坏，请重新下载。"

    public static func text(for error: any Error) -> String {
        if isOutOfSpace(error) { return "磁盘空间不足，请清理后重试。" }
        switch error {
        case let error as DictionaryServiceError: return text(for: error)
        case DictionaryDistributionError.tooManyLexicons: return "启用的词库超过 256 个，请先停用一部分。"
        case DictionaryDistributionError.newerWantedList: return "词库下载列表由更新版本的 App 写入，请先更新 App。"
        case DictionaryDistributionError.resourceMismatch: return "词库文件不完整或已损坏，请重新下载。"
        case DictionaryDistributionError.noPreviousRelease: return "没有可以回退的词库版本。"
        case is DictionaryOptionalDownloadInProgress: return "正在下载词库，请完成后再试。"
        case is DictionaryReceiptRepairRequired: return "词库校验记录已损坏，请重新安装词库。"
        case is CancellationError: return "操作已取消。"
        case let error as URLError:
            switch error.code {
            case .cancelled: return "操作已取消。"
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff:
                return "没有网络连接，请联网后重试。"
            case .timedOut, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .secureConnectionFailed:
                return "无法连接词库服务器，请稍后重试。"
            default: break
            }
        default: break
        }
        NSLog("Dictionary operation failed: %@", error.localizedDescription)
        return "词库操作失败，请稍后重试。"
    }

    private static func text(for error: DictionaryServiceError) -> String {
        switch error {
        case .notConfigured: "没有配置词库下载地址。"
        case .unreadableResponse: "词库服务器返回的数据无法识别。"
        case .installedUnreadable: "已安装的词库信息无法读取，请回退或重新安装。"
        case .notInstalled: "尚未安装基础词库，请先检查更新。"
        case .requiredFileDamaged: "基础词库文件缺失或损坏，请先检查更新以修复。"
        case .withdrawn: "这个词库版本已被撤回，不能安装。"
        case .preparedOutdated: "词库内容已变化，请重新安装更新。"
        case .http(let code, _): "词库服务器返回错误（HTTP \(code)），请稍后重试。"
        case .inUse: "这个词库正在使用，请先切换或停用。"
        case .notOptional(let id): "当前词库版本不提供可选词库“\(id)”。"
        }
    }

    /// URLSession and Foundation wrap the disk error at different depths.
    private static func isOutOfSpace(_ error: any Error) -> Bool {
        var next: NSError? = error as NSError
        while let current = next {
            if current.domain == NSCocoaErrorDomain && current.code == CocoaError.fileWriteOutOfSpace.rawValue
                || current.domain == NSPOSIXErrorDomain && current.code == Int(ENOSPC) { return true }
            next = current.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }
}
