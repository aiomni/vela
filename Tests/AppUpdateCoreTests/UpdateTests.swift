import XCTest
import CryptoKit
@testable import AppUpdateCore

final class UpdateTests: XCTestCase {
    func testReleaseOrderingUsesTheNumericVersionTupleWithOrWithoutTagPrefix() throws {
        let values = [0, 1, 2, 9, 10, 100]
        let ascending = values.flatMap { major in values.flatMap { minor in values.map { (major, minor, $0) } } }
        var previous: AppVersion?
        for (major, minor, patch) in ascending {
            let string = "\(major).\(minor).\(patch)"
            let version = try XCTUnwrap(AppVersion(string))
            XCTAssertEqual(AppVersion("v" + string), version)
            if let previous { XCTAssertLessThan(previous, version, string) }
            XCTAssertNil(AppVersion(string + "-rc.1"))
            previous = version
        }
        for patch in values {
            let result = try ReleaseUpdate.parse(release(), currentVersion: "0.0.\(patch)")
            XCTAssertEqual(result?.version, patch < 4 ? "0.0.4" : nil)
        }
    }

    func testVersionsNeverDowngradeOrTreatPrereleasesAsStable() {
        XCTAssertLessThan(AppVersion("v0.0.9")!, AppVersion("0.0.10")!)
        XCTAssertEqual(AppVersion("v1.2.3"), AppVersion("1.2.3"))
        for value in ["1.0", "1.2.3-beta.1", "-1.2.3", "1.2.3.4", "1/2/3", "999999999999999999999999999999.0.0"] {
            XCTAssertNil(AppVersion(value))
        }
        XCTAssertNil(try ReleaseUpdate.parse(release(), currentVersion: "0.0.4"))
        XCTAssertNil(try ReleaseUpdate.parse(release(), currentVersion: "0.0.5"))
    }

    func testSelectsSignedAssetAndRejectsUntrustedMetadata() throws {
        let selected = try XCTUnwrap(ReleaseUpdate.parse(release(), currentVersion: "0.0.3"))
        XCTAssertEqual(selected.version, "0.0.4")
        XCTAssertTrue(selected.assetURL.path.hasSuffix("-locally-signed.zip"))
        for changes: [String: Any] in [
            ["name": "Vela-0.0.4-macOS-arm64-unsigned.zip"],
            ["browser_download_url": "https://example.invalid/update.zip"],
            ["browser_download_url": "http://github.com/aiomni/vela/releases/download/v0.0.4/update.zip"],
            ["digest": "sha256:invalid"], ["size": 0], ["size": ReleaseUpdate.maximumArchiveSize + 1], ["state": "new"]
        ] {
            XCTAssertThrowsError(try ReleaseUpdate.parse(release(changes), currentVersion: "0.0.3"))
        }
        XCTAssertThrowsError(try ReleaseUpdate.parse(release(draft: true), currentVersion: "0.0.3"))
        XCTAssertThrowsError(try ReleaseUpdate.parse(release(prerelease: true), currentVersion: "0.0.3"))
    }

    func testStableUpgradeRequiresAnExplicitPrereleaseForTheSameVersion() throws {
        let rc = try XCTUnwrap(BundleRelease(version: "0.0.4", tag: "v0.0.4-rc.1", channel: "prerelease"))
        let stable = try XCTUnwrap(BundleRelease(version: "0.0.4", tag: "v0.0.4", channel: "stable"))
        let legacy = try XCTUnwrap(BundleRelease(version: "0.0.4"))
        let older = try XCTUnwrap(BundleRelease(version: "0.0.3", tag: "v0.0.3", channel: "stable"))
        let newer = try XCTUnwrap(BundleRelease(version: "0.0.5", tag: "v0.0.5-beta-2", channel: "prerelease"))
        XCTAssertEqual(rc.displayVersion, "0.0.4-rc.1")
        XCTAssertEqual(stable.displayVersion, "0.0.4")
        for installed in [rc, stable, legacy, older, newer] {
            let found = try ReleaseUpdate.parse(release(), current: installed)
            XCTAssertEqual(found?.version, installed == rc || installed == older ? "0.0.4" : nil)
            XCTAssertEqual(stable.upgrades(installed), found != nil)
            XCTAssertFalse(rc.upgrades(installed))
            XCTAssertFalse(newer.upgrades(installed))
        }
        XCTAssertFalse(legacy.upgrades(rc))
        XCTAssertThrowsError(try ReleaseUpdate.parse(release(prerelease: true), current: rc))
    }

    func testBundleMetadataRequiresMatchingSignedTagChannelVersionAndBuild() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let main = directory.appendingPathComponent("Vela.app")
        let viewer = UpdateInstaller.controllerURL(in: main)
        let base = ["CFBundleShortVersionString": "1.2.3", "CFBundleVersion": "42",
                    "VelaReleaseTag": "v1.2.3-rc.1", "VelaReleaseChannel": "prerelease"]
        func write(_ values: [String: Any], to app: URL) throws {
            let url = app.appendingPathComponent("Contents/Info.plist")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0).write(to: url)
        }
        try write(base, to: main)
        try write(base, to: viewer)
        XCTAssertEqual(try BundleRelease.read(from: main).channel, .prerelease)
        for (key, value) in [("VelaReleaseTag", "v1.2.3-rc.2"), ("VelaReleaseChannel", "stable"),
                             ("CFBundleShortVersionString", "1.2.4"), ("CFBundleVersion", "43")] {
            var altered = base
            altered[key] = value
            try write(altered, to: viewer)
            XCTAssertThrowsError(try BundleRelease.read(from: main))
        }
        for key in ["VelaReleaseTag", "VelaReleaseChannel"] {
            var altered: [String: Any] = base
            altered[key] = nil
            XCTAssertNil(BundleRelease(info: altered))
            altered[key] = false
            XCTAssertNil(BundleRelease(info: altered))
        }
        for tag in ["v1.2.3", "v1.2.3-rc.", "v1.2.3-rc..2", "v1.2.3-rc\n", "v1.2.3-rc/2", "v1.2.4-rc.1"] {
            XCTAssertNil(BundleRelease(version: "1.2.3", tag: tag, channel: "prerelease"))
        }
        try write(["CFBundleShortVersionString": "1.2.3", "CFBundleVersion": "1"], to: viewer)
        XCTAssertThrowsError(try BundleRelease.read(from: main))
        try write(["CFBundleShortVersionString": "1.2.3", "CFBundleVersion": "2"], to: main)
        XCTAssertNil(try BundleRelease.read(from: main).channel)
    }

    func testControllerShutdownIsRestrictedToTheSelectedInstallation() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let app = directory.appendingPathComponent("one/Vela.app")
        let otherApp = directory.appendingPathComponent("two/Vela.app")
        let local = UpdateInstaller.controllerURL(in: app)
        let other = UpdateInstaller.controllerURL(in: otherApp)
        for controller in [local, other] {
            try FileManager.default.createDirectory(at: controller, withIntermediateDirectories: true)
        }
        XCTAssertTrue(UpdateInstaller.ownsController(local, in: app))
        XCTAssertFalse(UpdateInstaller.ownsController(other, in: app))
        XCTAssertFalse(UpdateInstaller.ownsController(nil, in: app))
        try FileManager.default.removeItem(at: local)
        try FileManager.default.createSymbolicLink(at: local, withDestinationURL: other)
        XCTAssertFalse(UpdateInstaller.ownsController(local, in: app))
    }

    func testFailedHelperCleansOnlyItsPrivateDownloadAndRetainsUnrelatedCopies() throws {
        let manager = FileManager.default
        func makeCandidate(_ name: String) throws -> URL {
            let root = manager.temporaryDirectory.appendingPathComponent(name)
            try manager.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            addTeardownBlock { try? FileManager.default.removeItem(at: root) }
            let candidate = root.appendingPathComponent("extracted/Vela.app")
            try manager.createDirectory(at: candidate, withIntermediateDirectories: true)
            return candidate
        }
        let candidate = try makeCandidate("Vela-update-\(UUID().uuidString)")
        let unrelated = try makeCandidate("Vela-update-test-\(UUID().uuidString)")
        UpdateInstaller.discardCandidate(unrelated)
        XCTAssertTrue(manager.fileExists(atPath: unrelated.path))
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try child.run()
        child.waitUntilExit()
        let invalid = unrelated.deletingLastPathComponent().appendingPathComponent("unavailable.app")
        XCTAssertThrowsError(try UpdateInstaller.install(candidate: candidate, destination: invalid, parentPID: child.processIdentifier))
        XCTAssertFalse(manager.fileExists(atPath: candidate.deletingLastPathComponent().deletingLastPathComponent().path))
        XCTAssertTrue(manager.fileExists(atPath: unrelated.path))
    }

    func testRollbackFailureRetainsTheOldAppOutsideTheDownload() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let app = directory.appendingPathComponent("Vela.app"), staged = directory.appendingPathComponent("Staged.app")
        try Data("old".utf8).write(to: app)
        try Data("new".utf8).write(to: staged)
        XCTAssertThrowsError(try UpdateInstaller.replaceApplication(staged: staged, destination: app) { url in
            try FileManager.default.removeItem(at: url)
            throw UpdateError.processFailed
        })
        XCTAssertEqual(try Data(contentsOf: staged), Data("old".utf8))
    }

    func testArchiveDigestDetectsTruncationAndTampering() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("update.zip"), data = Data("signed archive fixture".utf8)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let update = ReleaseUpdate(version: "0.0.4", assetURL: URL(string: "https://github.com")!, digest: digest, size: data.count)
        try data.write(to: file)
        XCTAssertNoThrow(try update.verifyArchive(at: file))
        try Data("altered archive bytes".utf8).write(to: file)
        XCTAssertThrowsError(try update.verifyArchive(at: file))
        try data.dropLast().write(to: file)
        XCTAssertThrowsError(try update.verifyArchive(at: file))
    }

    func testArchivePathsCannotEscapeExtractionDirectory() throws {
        XCTAssertNoThrow(try UpdateInstaller.validateArchiveEntries("Vela.app/\nVela.app/Contents/MacOS/Vela\n__MACOSX/Vela.app/._Contents\n"))
        for entry in ["/Vela.app/file", "Vela.app/../../outside", "Vela.app/Contents/../outside", "Other.app/file", "Vela.app\\..\\file", ""] {
            XCTAssertThrowsError(try UpdateInstaller.validateArchiveEntries(entry))
        }
    }

    func testExpansionSizeIsBoundedBeforeExtractingTheArchive() throws {
        XCTAssertNoThrow(try UpdateInstaller.validateArchiveSummary("150 files, 123456789 bytes uncompressed, 30000000 bytes compressed: 76.0%"))
        XCTAssertThrowsError(try UpdateInstaller.validateArchiveSummary("2 files, 1073741825 bytes uncompressed, 100 bytes compressed"))
        XCTAssertThrowsError(try UpdateInstaller.validateArchiveSummary("unexpected output"))
    }

    func testCleanupNeverRemovesAnArbitraryCandidateDirectory() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let app = directory.appendingPathComponent("incoming/Vela.app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        UpdateInstaller.discardCandidate(app)
        XCTAssertTrue(FileManager.default.fileExists(atPath: app.path))
    }

    func testUnsignedBundleCannotEstablishAnUpdateIdentity() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        XCTAssertThrowsError(try UpdateSigningIdentity.read(from: directory))
    }

    func testFailedRelaunchRestoresOldApplication() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let old = directory.appendingPathComponent("Vela.app"), staged = directory.appendingPathComponent("new.app"), backup = directory.appendingPathComponent("backup.app")
        try Data("old app".utf8).write(to: old)
        try Data("new app".utf8).write(to: staged)
        XCTAssertThrowsError(try UpdateInstaller.replaceApplication(staged: staged, destination: old) { installed in
            XCTAssertEqual(try Data(contentsOf: installed), Data("new app".utf8))
            throw UpdateError.processFailed
        })
        XCTAssertEqual(try Data(contentsOf: old), Data("old app".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: backup.path))
    }

    func testSuccessfulReplacementRelaunchesAtOriginalPath() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let old = directory.appendingPathComponent("Vela.app"), staged = directory.appendingPathComponent("new.app"), backup = directory.appendingPathComponent("backup.app")
        try Data("old app".utf8).write(to: old)
        try Data("new app".utf8).write(to: staged)
        var launched: URL?
        try UpdateInstaller.replaceApplication(staged: staged, destination: old) { launched = $0 }
        XCTAssertEqual(launched, old)
        XCTAssertEqual(try Data(contentsOf: old), Data("new app".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: backup.path))
    }

    func testRepeatedInstallAttemptsLeaveTheLastSuccessfullyLaunchedBundleIntact() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let manager = FileManager.default
        for mask in 0..<16 {
            let directory = root.appendingPathComponent("trial-\(mask)")
            let installed = directory.appendingPathComponent("Vela.app")
            let staged = directory.appendingPathComponent("New Vela.app")
            func writeBundle(at url: URL, version: Int) throws {
                try manager.createDirectory(at: url, withIntermediateDirectories: true)
                try Data([UInt8(version)]).write(to: url.appendingPathComponent("build-\(version)"))
            }
            try writeBundle(at: installed, version: 0)
            var expected = 0
            for attempt in 1...4 {
                let shouldLaunch = mask & (1 << (attempt - 1)) != 0
                let context = "mask=\(mask), attempt=\(attempt)"
                try writeBundle(at: staged, version: attempt)
                var calls = 0
                func install() throws {
                    try UpdateInstaller.replaceApplication(staged: staged, destination: installed) { url in
                        calls += 1
                        XCTAssertEqual(url, installed, context)
                        XCTAssertEqual(try manager.contentsOfDirectory(atPath: url.path), ["build-\(attempt)"], context)
                        if !shouldLaunch { throw UpdateError.processFailed }
                    }
                }
                if shouldLaunch {
                    try install()
                    expected = attempt
                } else {
                    XCTAssertThrowsError(try install(), context)
                }
                XCTAssertEqual(calls, 1, context)
                XCTAssertEqual(try manager.contentsOfDirectory(atPath: directory.path), ["Vela.app"], context)
                XCTAssertEqual(try manager.contentsOfDirectory(atPath: installed.path), ["build-\(expected)"], context)
                XCTAssertEqual(try Data(contentsOf: installed.appendingPathComponent("build-\(expected)")),
                               Data([UInt8(expected)]), context)
            }
        }
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Vela-update-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    private func release(_ changes: [String: Any] = [:], draft: Bool = false, prerelease: Bool = false) -> Data {
        #if arch(arm64)
        let architecture = "arm64"
        #else
        let architecture = "x86_64"
        #endif
        let name = "Vela-0.0.4-macOS-\(architecture)-locally-signed.zip"
        var asset: [String: Any] = ["name": name, "browser_download_url": "https://github.com/aiomni/vela/releases/download/v0.0.4/\(name)", "size": 100, "state": "uploaded", "digest": "sha256:" + String(repeating: "a", count: 64)]
        asset.merge(changes) { _, new in new }
        return try! JSONSerialization.data(withJSONObject: ["tag_name": "v0.0.4", "draft": draft, "prerelease": prerelease, "assets": [asset]])
    }
}
