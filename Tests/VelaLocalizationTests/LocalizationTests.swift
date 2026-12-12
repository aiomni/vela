import AppKit
import XCTest
@testable import VelaLocalization
import RemoteCore

final class LocalizationTests: XCTestCase {
    func testEnglishIsDefaultAndSelectionPersists() throws {
        let domain = "VelaTests.Language." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer {
            defaults.removePersistentDomain(forName: domain)
            XCTAssertTrue(defaults.persistentDomain(forName: domain)?.isEmpty ?? true)
        }
        XCTAssertEqual(Localization.language(in: defaults), .english)
        Localization.setLanguage(.simplifiedChinese, in: defaults)
        XCTAssertEqual(defaults.string(forKey: Localization.preferenceKey), "zh-Hans")
        XCTAssertEqual(Localization.language(in: defaults), .simplifiedChinese)
        defaults.set("unsupported", forKey: Localization.preferenceKey)
        XCTAssertEqual(Localization.language(in: defaults), .english)
    }

    @MainActor
    func testBoundLabelsKeepOriginalKeysAndArgumentsWhenTranslationsCollide() throws {
        let singular = LocalizationUI.label("Color")
        let plural = LocalizationUI.label("Colors")
        let account = LocalizationUI.label("Verifying local account {0}…", "Connect {0}")
        let draft = NSTextField(string: "Connect")
        let shared = try XCTUnwrap(Localization.chinese["Color"])
        XCTAssertEqual(Localization.text(shared, language: .english), shared)
        for _ in 0..<3 {
            for language in [VelaLanguage.simplifiedChinese, .english] {
                for field in [singular, plural, account, draft] {
                    LocalizationUI.refreshLabel(field, language: language)
                }
                XCTAssertEqual(singular.stringValue, language == .english ? "Color" : shared)
                XCTAssertEqual(plural.stringValue, language == .english ? "Colors" : shared)
                XCTAssertTrue(account.stringValue.contains("Connect {0}"))
                XCTAssertEqual(draft.stringValue, "Connect")
            }
        }
        account.stringValue = "Disconnected"
        LocalizationUI.refreshLabel(account, language: .simplifiedChinese)
        XCTAssertEqual(account.stringValue, Localization.chinese["Disconnected"])
    }

    func testCatalogHasMatchingPlaceholdersAndEnglishKeys() throws {
        XCTAssertGreaterThan(Localization.chinese.count, 700)
        let markers = try NSRegularExpression(pattern: #"\{\d+\}"#)
        func slots(_ value: String) -> [String] {
            markers.matches(in: value, range: NSRange(value.startIndex..., in: value)).compactMap {
                Range($0.range, in: value).map { String(value[$0]) }
            }.sorted()
        }
        for (english, chinese) in Localization.chinese {
            XCTAssertFalse(english.unicodeScalars.contains { (0x3400...0x9fff).contains($0.value) }, english)
            XCTAssertFalse(chinese.isEmpty, english)
            XCTAssertEqual(slots(english), slots(chinese), english)
        }
    }

    func testKnownUnknownAndReverseTranslation() throws {
        let key = "Turn on keep-awake"
        let chinese = try XCTUnwrap(Localization.chinese[key])
        XCTAssertEqual(Localization.text(key, language: .english), key)
        XCTAssertEqual(Localization.text(key, language: .simplifiedChinese), chinese)
        XCTAssertEqual(Localization.text(chinese, language: .english), key)
        XCTAssertEqual(Localization.text("A user-defined display", language: .simplifiedChinese), "A user-defined display")
    }

    func testFormattedServerMessagesAndArguments() {
        let key = "Remote port {0} could not start: {1}"
        XCTAssertEqual(Localization.text(key, arguments: ["8443", "{0}"], language: .english), "Remote port 8443 could not start: {0}")
        XCTAssertEqual(Localization.text("Display {0}", arguments: ["Connect"], language: .simplifiedChinese).suffix(7), "Connect")
        let message = Localization.text("Display {0}", arguments: ["42"], language: .simplifiedChinese)
        XCTAssertEqual(Localization.text(message, language: .english), "Display 42")
        let expanded = Localization.text("Display 42", language: .simplifiedChinese)
        XCTAssertEqual(expanded, message)
    }

    func testLegacyRemoteStoreWinsWithoutCopyingOrOverwriting() throws {
        let support = FileManager.default.temporaryDirectory.appendingPathComponent("vela-migration-test-\(UUID())")
        defer { try? FileManager.default.removeItem(at: support) }
        let modern = support.appendingPathComponent("Vela/RemoteControl", isDirectory: true)
        let legacy = support.appendingPathComponent("AwakePet/RemoteControl", isDirectory: true)
        XCTAssertEqual(RemoteFiles.defaultDirectory(applicationSupport: support), modern)
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: modern, withIntermediateDirectories: true)
        let certificate = legacy.appendingPathComponent("server.crt")
        try Data("existing-trust".utf8).write(to: certificate)
        XCTAssertEqual(RemoteFiles.defaultDirectory(applicationSupport: support), legacy)
        XCTAssertEqual(try String(contentsOf: certificate, encoding: .utf8), "existing-trust")
        XCTAssertFalse(FileManager.default.fileExists(atPath: modern.appendingPathComponent("server.crt").path))
    }

    func testEveryCatalogTemplateTreatsInterpolatedArgumentsAsOpaque() throws {
        let marker = try NSRegularExpression(pattern: #"\{(\d+)\}"#)
        for (key, chinese) in Localization.chinese where key.contains("{") {
            for language in VelaLanguage.allCases {
                let template = language == .english ? key : chinese
                let input = template as NSString
                let matches = marker.matches(in: template, range: NSRange(location: 0, length: input.length))
                let slots = try matches.map { try XCTUnwrap(Int(input.substring(with: $0.range(at: 1)))) }
                guard let last = slots.max() else { continue }
                let arguments = (0...last).map { "📺\($0) {0} {1} $1\n" }
                let expected = NSMutableString(string: template)
                for (match, slot) in zip(matches, slots).reversed() {
                    expected.replaceCharacters(in: match.range, with: arguments[slot])
                }
                XCTAssertEqual(Localization.text(key, arguments: arguments, language: language),
                               expected as String, "\(language) \(key)")
            }
        }
    }
}
