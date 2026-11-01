import AppKit
@testable import CandidatePanelController
import HostSupport
import RustHostBridge
import XCTest

/// 像素对照用的离屏渲染（2026-10-13，UI-N 计划 Task U5）。
///
/// 默认跳过；设置 `LINGXI_UI_RENDER_SPEC` 指向本地 JSON 时，按其中的候选清单与强调色把
/// 收起/展开面板以 @2x 渲染为 PNG。候选清单只放在工作树忽略目录（`.local/ui-n/`），
/// 不进入提交的测试代码。JSON：`{"outputDirectory": "...", "accent": "RRGGBB",
/// "width": 398, "candidates": ["…"]}`。
final class PanelRenderHarnessTests: XCTestCase {
    private struct Spec: Decodable {
        let outputDirectory: String
        let accent: String
        let width: Double
        let candidates: [String]
    }

    @MainActor
    func testRenderCollapsedAndExpandedPanels() throws {
        guard let path = ProcessInfo.processInfo.environment["LINGXI_UI_RENDER_SPEC"] else {
            throw XCTSkip("LINGXI_UI_RENDER_SPEC 未设置：像素对照渲染只在本地校准时运行")
        }
        let spec = try JSONDecoder().decode(Spec.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        _ = NSApplication.shared
        let accent = try XCTUnwrap(Int(spec.accent, radix: 16)).map(CandidateTheme.srgb)
        let output = URL(fileURLWithPath: spec.outputDirectory, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for expanded in [false, true] {
            let image = try render(spec: spec, accent: try XCTUnwrap(accent), expanded: expanded)
            try image.write(to: output.appendingPathComponent(expanded ? "expanded.png" : "collapsed.png"))
        }
    }

    @MainActor
    private func render(spec: Spec, accent: NSColor, expanded: Bool) throws -> Data {
        let preferences = CandidateLayoutPreferences(orientation: .horizontal, horizontalWidth: spec.width)
        let source = CandidateAccentSource(systemAccentIsExplicit: { true }, loadClientAccent: { _ in nil })
        let panel = CandidatePanelController(preferences: preferences, readPreferences: { preferences },
                                             accentSource: source,
                                                 presentation: .offscreen
                                             )
        defer { panel.hide() }
        if expanded { XCTAssertTrue(panel.expandCandidates()) }
        let total = UInt32(spec.candidates.count)
        let measurement = try XCTUnwrap(panel.navigationMeasurement(total: total))
        let items = try spec.candidates.enumerated().map { index, text in
            CandidateLayoutItem(absoluteIndex: UInt32(index), text: text,
                width: try XCTUnwrap(StableNumberMetrics.cellWidth(text: text, fontPostScriptName: measurement.fontName,
                    fontSize: measurement.fontSize, numberMetrics: measurement.numberMetrics)))
        }
        var chain = CandidateRowChain(candidateRevision: 1, layoutRevision: 1, availableWidth: measurement.availableWidth,
                                      spacing: measurement.spacing, packing: measurement.packing)
        let window = Array(items.prefix(CandidateLayoutEngine.maximumCandidateWindow))
        try chain.append(RowBatch(start: 0, total: UInt32(window.count), items: window, hasMore: false))
        let viewport = try XCTUnwrap(chain.viewport(start: 0, highlight: 0, expanded: expanded))
        let frame = FrameSnapshot(generation: 1, sessionId: 1, preedit: [],
            candidates: viewport.items.map { CandidateItem(text: $0.text, keySpan: 1, kind: .word, source: .owned) },
            windowStart: 0, highlight: 0, commit: nil, hasMore: false, truncated: false, persistHint: 0, error: nil)
        let visible = VisibleCandidateSnapshot(activation: 1, handleIdentity: 1, generation: 1, candidateRevision: 1,
            layoutRevision: 1, absoluteIndices: viewport.items.map(\.absoluteIndex), highlight: 0)
        panel.setClientBundleIdentifier(nil)
        // 系统强调色恒为 accent：注入的 source 声明「显式」，再以主题覆盖到指定样本色。
        panel.show(frame: frame, viewport: viewport, visible: visible, numberMetrics: measurement.numberMetrics,
                   cursorRect: .zero, targetScreen: nil)
        let view = panel.listView
        view.theme = CandidateTheme.make(appearance: .light, reduceMotion: true, accent: accent)
        let size = view.measuredSize()
        view.frame = NSRect(origin: .zero, size: size)
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2),
            pixelsHigh: Int(size.height * 2), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = size
        NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
            view.cacheDisplay(in: view.bounds, to: rep)
        }
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }
}
