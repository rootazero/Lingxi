import Foundation
import Testing

struct BuildConfigurationTests {
    private let projectRoot: URL = {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }()

    @Test("iOS deployment target is 26.0")
    func deploymentTargetIsIOSTwentySix() throws {
        let project = try readProjectFile()
        #expect(project.contains("IPHONEOS_DEPLOYMENT_TARGET = 26.0;"))
    }

    @Test("shared scheme builds the app and keyboard extension")
    func sharedSchemeIncludesBothProducts() throws {
        let scheme = try read("LingxiIOS.xcodeproj/xcshareddata/xcschemes/LingxiIOS.xcscheme")
        #expect(scheme.contains("BlueprintName = \"LingxiApp\""))
        #expect(scheme.contains("BlueprintName = \"LingxiKeyboard\""))
    }

    @Test("keyboard extension declares the keyboard service point")
    func keyboardExtensionDeclaresKeyboardService() throws {
        let info = try read("LingxiKeyboard/Info.plist")
        #expect(info.contains("com.apple.keyboard-service"))
    }

    @Test("iOS package has no third-party keyboard framework dependency")
    func packageHasNoThirdPartyKeyboardFramework() throws {
        let package = try read("Package.swift").lowercased()
        #expect(!package.contains("keyboardkit"))
        #expect(!package.contains("tastyimitationkeyboard"))
        #expect(!package.contains("tasty"))
    }

    private func readProjectFile() throws -> String {
        try read("LingxiIOS.xcodeproj/project.pbxproj")
    }

    private func read(_ relativePath: String) throws -> String {
        let url = projectRoot.appendingPathComponent(relativePath)
        #expect(FileManager.default.fileExists(atPath: url.path), "Missing metadata file: \(relativePath)")
        return try String(contentsOf: url, encoding: .utf8)
    }
}
