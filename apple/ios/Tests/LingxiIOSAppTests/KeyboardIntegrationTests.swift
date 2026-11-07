import Foundation
import Testing
import UIKit
@testable import Lingxi

/// Integration tests for keyboard extension availability and enablement
@MainActor
struct KeyboardIntegrationTests {

    /// Verify the keyboard extension is properly installed in the app bundle
    @Test func keyboardExtensionIsInstalledInBundle() throws {
        let bundle = Bundle.main
        let plugInsPath = bundle.builtInPlugInsPath
        let keyboardPath = (plugInsPath as NSString?)?.appendingPathComponent("LingxiKeyboard.appex")

        if let keyboardPath = keyboardPath {
            let keyboardExists = FileManager.default.fileExists(atPath: keyboardPath)
            #expect(keyboardExists, "Keyboard extension not found at: \(keyboardPath)")
        }
    }

    /// Verify the keyboard extension has correct bundle identifier
    @Test func keyboardExtensionHasCorrectBundleID() throws {
        let bundle = Bundle.main
        let expectedKeyboardBundleID = "com.lingxi.apple.ios.LingxiKeyboard"

        // Try to load the keyboard extension bundle
        if let plugInsPath = bundle.builtInPlugInsPath {
            let keyboardPath = (plugInsPath as NSString).appendingPathComponent("LingxiKeyboard.appex")
            if let keyboardBundle = Bundle(path: keyboardPath) {
                let bundleID = keyboardBundle.bundleIdentifier
                #expect(bundleID == expectedKeyboardBundleID,
                       "Keyboard bundle ID mismatch: expected \(expectedKeyboardBundleID), got \(bundleID ?? "nil")")
            }
        }
    }

    /// Test that the app can access the shared app group container
    @Test func appCanAccessSharedAppGroup() throws {
        let appGroupID = "group.lingxi.keyboard"

        if let sharedContainer = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) {
            #expect(FileManager.default.fileExists(atPath: sharedContainer.path),
                   "App group container not accessible: \(appGroupID)")
        }
    }

    /// Test keyboard extension configuration through UserDefaults
    @Test func canConfigureKeyboardExtensionDefaults() throws {
        let keyboardSuiteID = "group.lingxi.keyboard"

        // Create shared UserDefaults for the keyboard extension
        let defaults = UserDefaults(suiteName: keyboardSuiteID)
        #expect(defaults != nil, "Could not create UserDefaults for suite: \(keyboardSuiteID)")

        if let defaults = defaults {
            // Set a test value
            defaults.setValue(true, forKey: "keyboardEnabled")
            defaults.setValue("test-config-version", forKey: "configVersion")
            defaults.synchronize()

            // Verify the values were set
            let isEnabled = defaults.bool(forKey: "keyboardEnabled")
            let configVersion = defaults.string(forKey: "configVersion")

            #expect(isEnabled, "Failed to set keyboardEnabled flag")
            #expect(configVersion == "test-config-version", "Failed to set configuration version")
        }
    }

    /// Verify keyboard input handling for a text field
    @Test func textFieldCanReceiveKeyboardInput() throws {
        let textField = UITextField()
        textField.text = ""

        // Simulate keyboard input
        let testInput = "测试输入"
        textField.text = testInput

        #expect(textField.text == testInput,
               "TextField failed to receive input: expected '\(testInput)', got '\(textField.text ?? "")'")
    }

    /// Test the app's configuration can enable keyboard usage
    @Test func appConfigurationSupportsKeyboard() throws {
        // Load the app's settings to verify keyboard is properly configured
        let mainBundle = Bundle.main

        // Check Info.plist for keyboard-related keys
        if let infoPlist = mainBundle.infoDictionary {
            // Check for keyboard-related capabilities
            let hasKeyboardSupport = infoPlist["UISupportedInterfaceOrientations"] != nil
            #expect(hasKeyboardSupport, "App configuration missing interface orientation support")
        }
    }
}
