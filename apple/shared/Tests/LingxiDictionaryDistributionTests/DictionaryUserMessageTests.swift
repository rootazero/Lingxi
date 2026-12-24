import Foundation
import Testing
@testable import LingxiDictionaryDistribution
@testable import LingxiDictionaryStorage

@Suite("词库错误的中文说明")
struct DictionaryUserMessageTests {
    private static let unknown = "词库操作失败，请稍后重试。"

    @Test(arguments: [
        (URLError(.notConnectedToInternet) as any Error, "没有网络连接，请联网后重试。"),
        (URLError(.networkConnectionLost), "没有网络连接，请联网后重试。"),
        (URLError(.timedOut), "无法连接词库服务器，请稍后重试。"),
        (URLError(.cannotConnectToHost), "无法连接词库服务器，请稍后重试。"),
        (CocoaError(.fileWriteOutOfSpace), "磁盘空间不足，请清理后重试。"),
        (URLError(.cannotWriteToFile, userInfo: [NSUnderlyingErrorKey: POSIXError(.ENOSPC)]), "磁盘空间不足，请清理后重试。"),
        (DictionaryOptionalDownloadInProgress(), "正在下载词库，请完成后再试。"),
        (DictionaryReceiptRepairRequired(), "词库校验记录已损坏，请重新安装词库。")
    ]) func knownErrorsAreExplained(error: any Error, expected: String) {
        #expect(DictionaryUserMessage.text(for: error) == expected)
    }

    @Test func unknownErrorsHideTheirDetail() {
        for error: any Error in [
            DictionaryDistributionError.invalid("Dictionary root is a symbolic link: /Users/someone/dict"),
            URLError(.badURL, userInfo: [NSLocalizedDescriptionKey: "https://user:secret@example.invalid"])
        ] {
            #expect(DictionaryUserMessage.text(for: error) == Self.unknown)
        }
    }
}

extension DictionaryServiceTests {
    @Test func serviceFailuresAreShownInChinese() async throws {
        let harness = try OptionalHarness()
        defer { harness.remove() }
        _ = try installRequiredScopedRelease(root: harness.root, channel: harness.server.channel, underPublishedID: true)
        let service = try harness.service()

        try harness.fail("moqi.tsv", "corrupt")
        await service.downloadOptional("moqi")
        #expect(await phase("moqi", service) == .failed("词库文件不完整或已损坏，请重新下载。"))
        harness.heal("moqi.tsv")
        #expect(await service.downloadOptional("moqi"))
        do {
            _ = try await service.removeOptional("moqi", activeIDs: ["moqi"])
            Issue.record("a table in use was removed")
        } catch { #expect(DictionaryUserMessage.text(for: error) == "这个词库正在使用，请先切换或停用。") }

        let table = try #require(try harness.installation.active()?.url(for: "moqi"))
        try FileManager.default.removeItem(at: table)
        #expect(await phase("moqi", try harness.service()) == .failed("文件已损坏，请重新下载。"))

        try FileManager.default.removeItem(at: harness.served.appendingPathComponent("release/moqi.tsv"))
        await service.downloadOptional("moqi")
        #expect(await phase("moqi", service) == .failed("词库服务器返回错误（HTTP 404），请稍后重试。"))
    }
}
