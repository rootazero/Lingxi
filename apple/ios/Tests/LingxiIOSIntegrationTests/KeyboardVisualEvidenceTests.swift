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
          [(false, false, KeyboardTraits.Contrast.normal), (false, true, KeyboardTraits.Contrast.normal),
           (true, false, KeyboardTraits.Contrast.normal), (true, true, KeyboardTraits.Contrast.normal),
           (false, false, KeyboardTraits.Contrast.high), (false, true, KeyboardTraits.Contrast.high),
           (true, false, KeyboardTraits.Contrast.high), (true, true, KeyboardTraits.Contrast.high)])
    func captureProductionCanvasAtRecordedNativeSizes(_ profile: String, _ context: (Bool, Bool, KeyboardTraits.Contrast)) throws {
        let (dark, search, contrast) = context
        let flow = try CanvasFlowFixture(profile: profile, dark: dark, search: search, contrast: contrast)
        defer { flow.close() }
        let contrastName = contrast == .high ? "high-contrast" : "normal-contrast"
        let stem = "\(profile)-\(dark ? "dark" : "light")-\(search ? "search" : "return")-\(contrastName)"
        try capture(flow, stem: stem, state: "idle")
        try flow.type("nihao")
        #expect(flow.session.frame?.candidates.first?.text == "你好")
        #expect(flow.root.keyboardLayout?.candidateStrip.cells.map { $0.candidate.identity } == flow.session.frame?.candidates.map(\.identity))
        try capture(flow, stem: stem, state: "composition")
    }

    @Test func simulatorKeyPathLatencyPercentiles() throws {
        let flow = try CanvasFlowFixture()
        defer { flow.close() }
        var samples: [Double] = []
        samples.reserveCapacity(200)
        for index in 0..<200 {
            try flow.session.handle(.reset(nowMs: UInt64(index)))
            flow.render()
            let start = DispatchTime.now().uptimeNanoseconds
            try flow.tap(.input("n"))
            let elapsed = DispatchTime.now().uptimeNanoseconds - start
            samples.append(Double(elapsed) / 1_000_000)
        }
        let result = ["sampleCount": samples.count,
                      "p50Ms": percentile(samples, 0.50),
                      "p95Ms": percentile(samples, 0.95),
                      "p99Ms": percentile(samples, 0.99),
                      "environment": "Debug iOS Simulator; production CanvasFlowFixture with real RustFFIEngine"] as [String: Any]
        let destination = CanvasFlowFixture.repository.appendingPathComponent("apple/ios/.build/final-fix/performance")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: destination.appendingPathComponent("simulator-key-path-percentiles.json"), options: .atomic)
        print("SIMULATOR_KEY_PATH_P50_P95_P99_MS \(percentile(samples, 0.50)) \(percentile(samples, 0.95)) \(percentile(samples, 0.99))")
        #expect(samples.count == 200 && samples.allSatisfy { $0 >= 0 })
    }

    private func percentile(_ values: [Double], _ probability: Double) -> Double {
        let sorted = values.sorted()
        let position = probability * Double(sorted.count - 1)
        let lower = Int(position.rounded(.down))
        let upper = Int(position.rounded(.up))
        if lower == upper { return sorted[lower] }
        let fraction = position - Double(lower)
        return sorted[lower] + (sorted[upper] - sorted[lower]) * fraction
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
            let font = KeyboardKeyView.font(for: key, traits: flow.root.traitCollection)
            return ["id": key.accessibilityIdentifier, "label": key.label,
                    "visualFrame": rect(key.visualFrame), "enabled": key.isEnabled,
                    "symbolName": key.symbolName ?? "", "secondaryLegend": key.secondaryLegend ?? "",
                    "fontName": font.fontName, "fontPointSize": font.pointSize,
                    "fontLineHeight": font.lineHeight, "fontAscender": font.ascender,
                    "textBaselineApplicable": key.symbolName == nil,
                    "calculatedBaselineY": key.visualFrame.y + key.visualFrame.height / 2 - min(key.visualFrame.height, font.lineHeight) / 2 + font.ascender + (key.secondaryLegend == nil ? 0 : 7)]
        } }
        let viewFrame = flow.controller.view.frame
        let rootFrame = flow.root.frame
        let rootWindowFrame = flow.root.convert(flow.root.bounds, to: flow.window)
        let rootScreenFrame = flow.window.screen.coordinateSpace.convert(flow.root.bounds, from: flow.root)
        let safeArea = flow.controller.view.safeAreaInsets
        let maxKeyBottom = layout.keys.map { $0.visualFrame.maxY }.max() ?? 0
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
                "safeAreaBottom": flow.traits.safeArea.bottom, "viewFrame": rect(viewFrame),
                "rootFrame": rect(rootFrame), "windowFrame": rect(flow.window.frame),
                "rootWindowFrame": rect(rootWindowFrame), "rootScreenFrame": rect(rootScreenFrame),
                "viewSafeAreaInsets": [safeArea.top, safeArea.left, safeArea.bottom, safeArea.right],
                "rootContentBottom": rootScreenFrame.maxY, "maxKeyVisualBottom": maxKeyBottom,
                "keyBottomGap": rootScreenFrame.maxY - maxKeyBottom,
                "mode": String(describing: layout.mode),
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
    private func rect(_ frame: CGRect) -> [Double] { [frame.origin.x, frame.origin.y, frame.width, frame.height] }
    private func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
}
