import Foundation

enum GeneralExpressionDataset: Equatable {
    case legacy
    case productiveShort20261108

    enum SelectionError: Error, Equatable {
        case unknownDataset(String)
    }

    static func load(environment: [String: String] = ProcessInfo.processInfo.environment) throws -> Self {
        switch environment["LINGXI_EXPRESSION_DATASET"] {
        case nil, "", "legacy":
            return .legacy
        case "productive-short-2026-11-08":
            return .productiveShort20261108
        case let value? where !value.isEmpty:
            throw SelectionError.unknownDataset(value)
        default:
            return .legacy
        }
    }

    func fixtureRoot(repositoryRoot: URL) -> URL {
        switch self {
        case .legacy:
            return repositoryRoot.appendingPathComponent("core/tools/experiments/general_expression")
        case .productiveShort20261108:
            return repositoryRoot.appendingPathComponent("core/tools/experiments/general_expression/productive_short_20261108")
        }
    }
}
