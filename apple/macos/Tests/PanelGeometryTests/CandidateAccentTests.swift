import AppKit
@testable import CandidatePanelController
import HostSupport
import RustHostBridge
import XCTest

/// 2026-10-13（spec §11.2-2 / §11.3）：选中胶囊跟随强调色，底栏等角色按 N3/N4 观测。
final class CandidateAccentTests: XCTestCase {
    private let yellow = NSColor(srgbRed: 0xFC / 255.0, green: 0xB8 / 255.0, blue: 0x27 / 255.0, alpha: 1)
    private let green = NSColor(srgbRed: 0x28 / 255.0, green: 0xCD / 255.0, blue: 0x41 / 255.0, alpha: 1)
    private let blue = NSColor(srgbRed: 0, green: 0x7A / 255.0, blue: 1, alpha: 1)

    func testExplicitSystemAccentOverridesClientAccent() {
        let resolved = CandidateAccent.resolve(systemAccentIsExplicit: true, clientAccent: yellow, systemAccent: green)
        XCTAssertEqual(resolved, green)
    }

    func testMulticolorModeUsesClientAccent() {
        let resolved = CandidateAccent.resolve(systemAccentIsExplicit: false, clientAccent: yellow, systemAccent: blue)
        XCTAssertEqual(resolved, yellow)
    }

    func testMissingClientAccentFallsBackToSystemAccent() {
        let resolved = CandidateAccent.resolve(systemAccentIsExplicit: false, clientAccent: nil, systemAccent: blue)
        XCTAssertEqual(resolved, blue)
    }

    func testSelectionFillIsTheOpaqueAccentWithWhiteText() throws {
        let translucent = yellow.withAlphaComponent(0.4)
        for appearance in [CandidateTheme.Appearance.light, .dark] {
            let theme = CandidateTheme.make(appearance: appearance, reduceMotion: false, accent: translucent)
            let fill = try XCTUnwrap(theme.selectionFill.usingColorSpace(.sRGB))
            XCTAssertEqual(fill.redComponent, 0xFC / 255.0, accuracy: 0.002)
            XCTAssertEqual(fill.greenComponent, 0xB8 / 255.0, accuracy: 0.002)
            XCTAssertEqual(fill.blueComponent, 0x27 / 255.0, accuracy: 0.002)
            XCTAssertEqual(fill.alphaComponent, 1, "胶囊不透明，不得沿用 accent 的 alpha")
            XCTAssertEqual(theme.selectedTextColor, .white)
        }
    }

    func testFooterRolesMatchObservedSamples() throws {
        let theme = CandidateTheme.make(appearance: .light, reduceMotion: false, accent: blue)
        XCTAssertEqual(theme.footerFont.pointSize, 16)
        func hex(_ color: NSColor) throws -> Int {
            let c = try XCTUnwrap(color.usingColorSpace(.sRGB))
            XCTAssertEqual(c.alphaComponent, 1)
            return Int((c.redComponent * 255).rounded()) << 16 | Int((c.greenComponent * 255).rounded()) << 8
                | Int((c.blueComponent * 255).rounded())
        }
        XCTAssertEqual(try hex(theme.footer.fill), 0xE2E2E2)
        XCTAssertEqual(try hex(theme.footer.stroke), 0xCACACA)
        XCTAssertEqual(try hex(theme.footer.selectedFill), 0xCECECE)
        XCTAssertEqual(try hex(theme.footer.separator), 0xAEAEAE)
        XCTAssertEqual(try hex(theme.footer.textColor), 0x959595)
        XCTAssertEqual(try hex(theme.footer.selectedTextColor), 0x818181)
    }

    @MainActor
    func testSupplementStarIsSmallAndUpperRight() {
        _ = NSApplication.shared
        let preferences = CandidateLayoutPreferences(orientation: .horizontal, horizontalWidth: 398)
        let view = CandidateListView()
        view.preferences = preferences
        let cell = CandidateSupplementCell(index: 0, text: "继续", frame: CGRect(x: 20, y: 10, width: 120, height: 24))
        let star = view.supplementStarRect(for: cell)
        XCTAssertNotNil(star)
        let rect = star!
        XCTAssertLessThan(rect.width, CorrectionAccent.sideLength(for: view.theme.candidateFont.pointSize))
        XCTAssertGreaterThanOrEqual(rect.minX, cell.frame.midX)
        XCTAssertGreaterThanOrEqual(rect.minY, cell.frame.minY)
        XCTAssertLessThanOrEqual(rect.maxX, cell.frame.maxX)
        XCTAssertLessThanOrEqual(rect.maxY, cell.frame.maxY)
    }

    @MainActor
    func testSourceLoadsEachClientAccentOnceAndHonoursExplicitSystemAccent() {
        let yellow = self.yellow
        var loads: [String] = []
        final class ExplicitFlag: @unchecked Sendable {
            var value = false
        }
        let explicitFlag = ExplicitFlag()
        let source = CandidateAccentSource(systemAccentIsExplicit: { explicitFlag.value },
            loadClientAccent: { identifier in
                loads.append(identifier)
                return identifier == "com.example.notes" ? yellow : nil
            })
        XCTAssertEqual(source.accent(forClientBundleIdentifier: "com.example.notes"), yellow)
        XCTAssertEqual(source.accent(forClientBundleIdentifier: "com.example.notes"), yellow)
        XCTAssertEqual(source.accent(forClientBundleIdentifier: "com.example.plain"), .controlAccentColor)
        XCTAssertEqual(source.accent(forClientBundleIdentifier: "com.example.plain"), .controlAccentColor)
        XCTAssertEqual(source.accent(forClientBundleIdentifier: nil), .controlAccentColor)
        XCTAssertEqual(loads, ["com.example.notes", "com.example.plain"], "每个 bundle 只读一次（含无强调色的结果）")
        explicitFlag.value = true
        XCTAssertEqual(source.accent(forClientBundleIdentifier: "com.example.notes"), .controlAccentColor)
    }

    @MainActor
    func testPanelPaintsThePillWithTheActivatedClientAccent() throws {
        _ = NSApplication.shared
        let yellow = self.yellow
        let source = CandidateAccentSource(systemAccentIsExplicit: { false },
            loadClientAccent: { $0 == "com.example.notes" ? yellow : nil })
        let preferences = CandidateLayoutPreferences(orientation: .horizontal, horizontalWidth: 398)
        let panel = CandidatePanelController(preferences: preferences, readPreferences: { preferences },
                                             accentSource: source,
                                                 presentation: .offscreen
                                             )
        defer { panel.hide() }
        panel.setClientBundleIdentifier("com.example.notes")
        let frame = FrameSnapshot(generation: 1, sessionId: 1, preedit: [],
            candidates: [CandidateItem(text: "原创", keySpan: 2, kind: .word, source: .owned)],
            windowStart: 0, highlight: 0, commit: nil, hasMore: false,
            truncated: false, persistHint: 0, error: nil)
        panel.show(frame: frame, cursorRect: .zero, targetScreen: nil)
        let fill = try XCTUnwrap(panel.listView.theme.selectionFill.usingColorSpace(.sRGB))
        XCTAssertEqual(fill.redComponent, 0xFC / 255.0, accuracy: 0.002)
        XCTAssertEqual(fill.greenComponent, 0xB8 / 255.0, accuracy: 0.002)
        panel.setClientBundleIdentifier(nil)
        panel.hide()
        panel.show(frame: frame, cursorRect: .zero, targetScreen: nil)
        XCTAssertEqual(panel.listView.theme.selectionFill,
                       NSColor.controlAccentColor.usingColorSpace(.sRGB)?.withAlphaComponent(1))
    }

    @MainActor
    func testSystemAccentChangeTakesEffectAtTheNextComposition() throws {
        _ = NSApplication.shared
        let yellow = self.yellow
        final class ExplicitFlag: @unchecked Sendable {
            var value = false
        }
        let explicitFlag = ExplicitFlag()
        let source = CandidateAccentSource(systemAccentIsExplicit: { explicitFlag.value },
            loadClientAccent: { _ in yellow })
        let preferences = CandidateLayoutPreferences(orientation: .horizontal, horizontalWidth: 398)
        let panel = CandidatePanelController(preferences: preferences, readPreferences: { preferences },
                                             accentSource: source,
                                                 presentation: .offscreen
                                             )
        defer { panel.hide() }
        panel.setClientBundleIdentifier("com.example.notes")
        let frame = FrameSnapshot(generation: 1, sessionId: 1, preedit: [],
            candidates: [CandidateItem(text: "原创", keySpan: 2, kind: .word, source: .owned)],
            windowStart: 0, highlight: 0, commit: nil, hasMore: false,
            truncated: false, persistHint: 0, error: nil)
        panel.show(frame: frame, cursorRect: .zero, targetScreen: nil)
        // 用户在系统设置改为固定强调色：同一组合内不变，下一组合重新解析。
        explicitFlag.value = true
        panel.show(frame: frame, cursorRect: .zero, targetScreen: nil)
        XCTAssertEqual(panel.listView.theme.selectionFill.usingColorSpace(.sRGB)?.redComponent ?? 0,
                       0xFC / 255.0, accuracy: 0.002)
        panel.hide()
        panel.show(frame: frame, cursorRect: .zero, targetScreen: nil)
        XCTAssertEqual(panel.listView.theme.selectionFill,
                       NSColor.controlAccentColor.usingColorSpace(.sRGB)?.withAlphaComponent(1))
    }
}
