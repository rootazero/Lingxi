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

    @Test("app target depends on the keyboard extension")
    func appDependsOnKeyboardExtension() throws {
        let objects = try projectObjects()
        let app = try target(named: "LingxiApp", in: objects)
        let keyboard = try target(named: "LingxiKeyboard", in: objects)
        let dependencies = try #require(app.value["dependencies"] as? [String])
        #expect(dependencies.contains { objects[$0]?["target"] as? String == keyboard.key })
    }

    @Test("app embeds the keyboard product in PlugIns")
    func appEmbedsKeyboardExtension() throws {
        let objects = try projectObjects()
        let app = try target(named: "LingxiApp", in: objects)
        let keyboard = try target(named: "LingxiKeyboard", in: objects)
        let product = try #require(keyboard.value["productReference"] as? String)
        let phases = try #require(app.value["buildPhases"] as? [String])
        let embedPhase = try #require(phases.compactMap { objects[$0] }.first {
            $0["isa"] as? String == "PBXCopyFilesBuildPhase"
                && String(describing: $0["dstSubfolderSpec"] ?? "") == "13"
        })
        #expect(embedPhase["dstPath"] as? String == "")
        let files = try #require(embedPhase["files"] as? [String])
        #expect(files.contains { objects[$0]?["fileRef"] as? String == product })
    }

    @Test("app target compiles its universal AppIcon asset")
    func appCompilesTheAppIconCatalog() throws {
        let objects = try projectObjects()
        let app = try target(named: "LingxiApp", in: objects)
        let phases = try #require(app.value["buildPhases"] as? [String])
        let resourceFiles = phases.compactMap { objects[$0] }
            .filter { $0["isa"] as? String == "PBXResourcesBuildPhase" }
            .flatMap { $0["files"] as? [String] ?? [] }
        #expect(resourceFiles.contains { file in
            guard let reference = objects[file]?["fileRef"] as? String else { return false }
            return objects[reference]?["path"] as? String == "Assets.xcassets"
        })
        let iconDirectory = projectRoot.appendingPathComponent("LingxiApp/Assets.xcassets/AppIcon.appiconset")
        let contents = try JSONSerialization.jsonObject(with: Data(contentsOf: iconDirectory.appendingPathComponent("Contents.json")))
        let images = try #require((contents as? [String: Any])?["images"] as? [[String: Any]])
        let image = try #require(images.first)
        #expect(image["idiom"] as? String == "universal")
        #expect(image["platform"] as? String == "ios")
        #expect(image["size"] as? String == "1024x1024")
        let filename = try #require(image["filename"] as? String)
        #expect(FileManager.default.fileExists(atPath: iconDirectory.appendingPathComponent(filename).path))
    }

    @Test("keyboard bundle ID is contained by app ID in every configuration")
    func bundleIdentifiersMatchContainment() throws {
        let objects = try projectObjects()
        let app = try target(named: "LingxiApp", in: objects)
        let keyboard = try target(named: "LingxiKeyboard", in: objects)
        let appIDs = try bundleIdentifiers(for: app.value, in: objects)
        let keyboardIDs = try bundleIdentifiers(for: keyboard.value, in: objects)
        #expect(!appIDs.isEmpty)
        #expect(appIDs.keys.sorted() == keyboardIDs.keys.sorted())
        for (configuration, appID) in appIDs {
            let keyboardID = try #require(keyboardIDs[configuration])
            #expect(keyboardID == "\(appID).keyboard")
        }
        for path in ["LingxiApp/Info.plist", "LingxiKeyboard/Info.plist"] {
            let info = try propertyList(at: path)
            #expect(info["CFBundleIdentifier"] as? String == "$(PRODUCT_BUNDLE_IDENTIFIER)")
        }
    }

    @Test("app and extension declare their executable for bundle validation")
    func bundlesDeclareExecutableNames() throws {
        for path in ["LingxiApp/Info.plist", "LingxiKeyboard/Info.plist"] {
            let info = try propertyList(at: path)
            #expect(info["CFBundleExecutable"] as? String == "$(EXECUTABLE_NAME)")
        }
    }

    @Test("main app declares microphone and speech usage copy")
    func appDeclaresVoicePrivacyCopy() throws {
        let info = try propertyList(at: "LingxiApp/Info.plist")
        #expect((info["NSMicrophoneUsageDescription"] as? String)?.isEmpty == false)
        #expect((info["NSSpeechRecognitionUsageDescription"] as? String)?.isEmpty == false)
    }

    @Test("keyboard extension declares reviewed voice privacy copy")
    func keyboardDeclaresVoicePrivacyCopy() throws {
        let info = try propertyList(at: "LingxiKeyboard/Info.plist")
        #expect((info["NSMicrophoneUsageDescription"] as? String)?.isEmpty == false)
        #expect((info["NSSpeechRecognitionUsageDescription"] as? String)?.isEmpty == false)
    }

    @Test("voice SDK is linked by the app and keyboard when recording is enabled")
    func voiceSDKLinksReviewedRecordingTargets() throws {
        let objects = try projectObjects()
        let app = try target(named: "LingxiApp", in: objects)
        let keyboard = try target(named: "LingxiKeyboard", in: objects)
        func packageNames(_ target: [String: Any]) -> [String] {
            (target["packageProductDependencies"] as? [String] ?? []).compactMap { id in
                objects[id]?["productName"] as? String
            }
        }
        #expect(packageNames(app.value).contains("LingxiIOSVoice"))
        #expect(packageNames(app.value).contains("LingxiIOSAI"))
        #expect(packageNames(app.value).contains("LingxiVoiceContracts"))
        #expect(packageNames(keyboard.value).contains("LingxiIOSVoice"))
    }

    @Test("Rust-dependent SwiftPM products are static for the final App archive link")
    func rustDependentProductsAreStatic() throws {
        let package = try read("Package.swift")
        #expect(package.contains(".library(name: \"LingxiIOSRustBridge\", type: .static"))
        #expect(package.contains(".library(name: \"LingxiIOSAI\", type: .static"))
        #expect(package.contains(".library(name: \"LingxiIOSVoice\", type: .static"))
    }

    @Test("keyboard extension remains extension-safe with reviewed voice boundary")
    func keyboardVoiceBoundaryIsReviewed() throws {
        let project = try readProjectFile()
        #expect(project.contains("APPLICATION_EXTENSION_API_ONLY = YES;"))
        #expect(!project.contains("LingxiKeyboard/VoiceSettingsViewController.swift"))
        #expect(!project.contains("LingxiKeyboard/AVFAudio"))
    }

    @Test("extension resource folders preserve the flat iOS bundle layout")
    func extensionResourceFoldersPreserveFlatBundleLayout() throws {
        let objects = try projectObjects()
        let keyboard = try target(named: "LingxiKeyboard", in: objects)
        let phases = try #require(keyboard.value["buildPhases"] as? [String])
        let resources = try #require(phases.compactMap { objects[$0] }.first {
            $0["isa"] as? String == "PBXResourcesBuildPhase"
        })
        let files = try #require(resources["files"] as? [String])
        for file in files {
            let reference = try #require(objects[file]?["fileRef"] as? String)
            if objects[reference]?["lastKnownFileType"] as? String == "folder" {
                let path = try #require(objects[reference]?["path"] as? String)
                let name = (path as NSString).lastPathComponent
                #expect(name != "Resources")
                #expect(name != "Contents")
            }
        }
    }

    private func projectObjects() throws -> [String: [String: Any]] {
        let project = try propertyList(at: "LingxiIOS.xcodeproj/project.pbxproj")
        return try #require(project["objects"] as? [String: [String: Any]])
    }

    private func target(
        named name: String, in objects: [String: [String: Any]]
    ) throws -> (key: String, value: [String: Any]) {
        try #require(objects.first {
            $0.value["isa"] as? String == "PBXNativeTarget" && $0.value["name"] as? String == name
        })
    }

    private func bundleIdentifiers(
        for target: [String: Any], in objects: [String: [String: Any]]
    ) throws -> [String: String] {
        let listID = try #require(target["buildConfigurationList"] as? String)
        let configurations = try #require(objects[listID]?["buildConfigurations"] as? [String])
        let pairs = try configurations.map { id in
            let name = try #require(objects[id]?["name"] as? String)
            let settings = try #require(objects[id]?["buildSettings"] as? [String: Any])
            let identifier = try #require(settings["PRODUCT_BUNDLE_IDENTIFIER"] as? String)
            return (name, identifier)
        }
        return Dictionary(uniqueKeysWithValues: pairs)
    }

    private func propertyList(at relativePath: String) throws -> [String: Any] {
        let data = try Data(contentsOf: projectRoot.appendingPathComponent(relativePath))
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
        return try #require(plist as? [String: Any])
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
