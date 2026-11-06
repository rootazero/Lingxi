import CryptoKit
import Foundation
import LingxiIOSLayout
import LingxiIOSShared
import Testing
import UIKit

/// Hostless production view layers, not an installed extension or an Apple keyboard.
@MainActor
@Suite(.serialized)
struct KeyboardVisualEvidenceTests {
    @Test(arguments: ["iphone", "ipadmini", "ipad11", "ipad13"],
          [(false, false), (false, true), (true, false), (true, true)])
    func captureProductionCanvasAtRecordedNativeSizes(_ profile: String, _ context: (Bool, Bool)) throws {
        let (dark, search) = context
        let flow = try CanvasFlowFixture(profile: profile, dark: dark, search: search)
        defer { flow.close() }
        let stem = "\(profile)-\(dark ? "dark" : "light")-\(search ? "search" : "return")"
        try capture(flow, stem: stem, state: "idle")
        try flow.type("nihao")
        #expect(flow.session.frame?.candidates.first?.text == "你好")
        #expect(flow.root.keyboardLayout?.candidateStrip.cells.map { $0.candidate.identity } == flow.session.frame?.candidates.map(\.identity))
        try capture(flow, stem: stem, state: "composition")
    }

    private func capture(_ flow: CanvasFlowFixture, stem: String, state: String) throws {
        let destination = CanvasFlowFixture.repository.appendingPathComponent("apple/ios/.build/final-fix/visual-evidence")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        flow.controller.view.layoutIfNeeded()
        flow.root.layoutIfNeeded()
        flow.root.setNeedsDisplay()
        // The hostless process cannot publish a complete drawHierarchy snapshot. Render the
        // ACTUAL production UIView layers, explicitly excluding system backdrop/blur fidelity.
        // No replacement drawing implementation or manually reconstructed keyboard is used.
        let format = UIGraphicsImageRendererFormat()
        format.scale = flow.scale
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: flow.root.bounds.size, format: format).image { context in
            flow.controller.view.layer.render(in: context.cgContext)
        }
        for key in (flow.root.keyboardLayout?.rows.flatMap { $0 } ?? []) + (flow.root.keyboardLayout?.bottomActions ?? []) {
            if let symbol = key.symbolName { #expect(UIImage(systemName: symbol) != nil) }
        }
        let cgImage = try #require(image.cgImage)
        #expect(cgImage.width == Int(flow.traits.canvasWidth * flow.scale))
        #expect(cgImage.height == Int(flow.traits.availableHeight * flow.scale))
        let filename = "\(stem)-\(state)"
        let png = try #require(image.pngData())
        try png.write(to: destination.appendingPathComponent(filename + ".png"), options: .atomic)
        var metadata = try metadata(flow, state: state)
        metadata["pngSHA256"] = digest(png)
        metadata["capturedAtUTC"] = ISO8601DateFormatter().string(from: Date())
        metadata["materialBackdropCaptured"] = false
        let data = try JSONSerialization.data(withJSONObject: metadata, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: destination.appendingPathComponent(filename + ".json"), options: .atomic)
    }

    private func metadata(_ flow: CanvasFlowFixture, state: String) throws -> [String: Any] {
        let layout = try #require(flow.root.keyboardLayout)
        let rows = layout.rows.map { row in row.map { key -> [String: Any] in
            let font = key.label.count > 2 ? UIFont.systemFont(ofSize: 15) : KeyboardKeyView.font(for: flow.root.traitCollection)
            return ["id": key.accessibilityIdentifier, "label": key.label,
                    "visualFrame": rect(key.visualFrame), "enabled": key.isEnabled,
                    "symbolName": key.symbolName ?? "", "secondaryLegend": key.secondaryLegend ?? "",
                    "fontName": font.fontName, "fontPointSize": font.pointSize,
                    "fontLineHeight": font.lineHeight, "fontAscender": font.ascender,
                    "textBaselineApplicable": key.symbolName == nil && key.action != .space,
                    "calculatedBaselineY": key.visualFrame.y + key.visualFrame.height / 2 - min(key.visualFrame.height, font.lineHeight) / 2 + font.ascender + (key.secondaryLegend == nil ? 0 : 7)]
        } }
        return ["kind": "hostless-production-UIKit-layers", "profile": flow.profile, "state": state,
                "renderer": "KeyboardRootView -> KeyboardDrawingSurface; controller.view.layer.render; actual production canvas, system UIVisualEffectView backdrop NOT captured",
                "backdrop": "synthetic uniform UIColor.systemBackground; not the native capture host backdrop",
                "runtime": UIDevice.current.systemVersion,
                "simulatedIdiom": flow.traits.idiom == .phone ? "phone" : "pad",
                "actualRunnerIdiom": UIDevice.current.userInterfaceIdiom.rawValue,
                "style": flow.root.traitCollection.userInterfaceStyle.rawValue,
                "returnAction": String(describing: flow.traits.returnAction),
                "contentSize": flow.root.traitCollection.preferredContentSizeCategory.rawValue,
                "scale": flow.scale, "width": flow.traits.canvasWidth, "height": flow.traits.availableHeight,
                "safeAreaBottom": flow.traits.safeArea.bottom, "mode": String(describing: layout.mode),
                "rows": rows, "candidateFrame": rect(layout.candidateStrip.frame),
                "candidateOrder": layout.candidateStrip.cells.map { $0.candidate.text },
                "candidateIndices": layout.candidateStrip.cells.map { $0.candidate.absoluteIndex },
                "fixture": "original sample.tsv via lawful sample.lx; no user text",
                "sourceSHA256": try sourceHashes()]
    }

    private func sourceHashes() throws -> [String: String] {
        let ios = CanvasFlowFixture.repository.appendingPathComponent("apple/ios")
        let directories = ["LingxiKeyboard", "Sources/LingxiIOSLayout", "Sources/LingxiIOSRustBridge", "Sources/LingxiIOSShared", "Tests/LingxiIOSIntegrationTests"]
        var result: [String: String] = [:]
        for directory in directories {
            let url = ios.appendingPathComponent(directory)
            for file in try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) where file.pathExtension == "swift" {
                result["apple/ios/\(directory)/\(file.lastPathComponent)"] = digest(try Data(contentsOf: file))
            }
        }
        let classifier = "apple/macos/Sources/HostSupport/AsciiStructureContext.swift"
        result[classifier] = digest(try Data(contentsOf: CanvasFlowFixture.repository.appendingPathComponent(classifier)))
        return result
    }

    private func rect(_ frame: KeyboardRect) -> [Double] { [frame.x, frame.y, frame.width, frame.height] }
    private func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
}
