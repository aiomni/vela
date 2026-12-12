import Foundation
import VelaResources
import XCTest

final class PackageResourcesTests: XCTestCase {
    private func makeApp(in root: URL) throws -> Bundle {
        let url = root.appendingPathComponent("Test.app")
        let contents = url.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents.appendingPathComponent("Resources"),
                                                withIntermediateDirectories: true)
        let info = ["CFBundleIdentifier": "app.aiomni.vela.test." + UUID().uuidString,
                    "CFBundleName": "Test", "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
        return try XCTUnwrap(Bundle(url: url))
    }

    func testAppUsesOnlyEmbeddedResourcesEvenWithNoBuildDirectory() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let owner = try makeApp(in: root)
        let resources = try XCTUnwrap(owner.resourceURL)
        func forbiddenFallback() -> Bundle {
            XCTFail("A packaged executable must not evaluate SwiftPM's generated accessor")
            return .main
        }
        for name in ["Vela_Vela", "Vela_VelaLocalization", "Vela_RemoteServer"] {
            let nested = resources.appendingPathComponent(name + ".bundle")
            try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
            let file = nested.appendingPathComponent("marker.txt")
            try Data(name.utf8).write(to: file)
            let bundle = try XCTUnwrap(PackageResources.bundle(named: name, in: owner, development: forbiddenFallback()))
            XCTAssertTrue(PackageResources.isEmbedded(bundle, in: owner))
            XCTAssertFalse(PackageResources.isEmbedded(.main, in: owner))
            let marker = try XCTUnwrap(bundle.url(forResource: "marker", withExtension: "txt"))
            XCTAssertEqual(try String(contentsOf: marker, encoding: .utf8), name)
        }
        XCTAssertNil(PackageResources.bundle(named: "Missing", in: owner, development: forbiddenFallback()))
    }

    func testUnbundledToolsUseSwiftPMResources() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".bundle")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let tool = try XCTUnwrap(Bundle(url: directory))
        XCTAssertTrue(PackageResources.bundle(named: "Vela_Vela", in: tool, development: .main) === Bundle.main)
    }
}
