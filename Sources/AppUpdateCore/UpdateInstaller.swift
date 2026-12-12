import Foundation
import Security
import CryptoKit
import Darwin

public struct UpdateSigningIdentity {
    let requirement: SecRequirement
    let certificateHash: Data

    private static func staticCode(_ app: URL) throws -> SecStaticCode {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess,
              let code else { throw UpdateError.invalidSignature }
        return code
    }

    private static func certificate(_ code: SecStaticCode) throws -> Data {
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let info = information as? [String: Any],
              let certificates = info[kSecCodeInfoCertificates as String] as? [SecCertificate],
              let leaf = certificates.first else { throw UpdateError.invalidSignature }
        return Data(SHA256.hash(data: SecCertificateCopyData(leaf) as Data))
    }

    public static func read(from app: URL) throws -> Self {
        let code = try staticCode(app)
        var requirement: SecRequirement?
        guard SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures | kSecCSCheckNestedCode), nil) == errSecSuccess,
              SecCodeCopyDesignatedRequirement(code, [], &requirement) == errSecSuccess,
              let requirement else { throw UpdateError.invalidSignature }
        return Self(requirement: requirement, certificateHash: try certificate(code))
    }

    public func validate(_ app: URL) throws {
        let code = try Self.staticCode(app)
        guard SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures | kSecCSCheckNestedCode), requirement) == errSecSuccess,
              try Self.certificate(code) == certificateHash else { throw UpdateError.invalidSignature }
    }
}

public enum UpdateInstaller {
    static func controllerURL(in app: URL) -> URL {
        app.appendingPathComponent("Contents/Applications/VelaConnect.app", isDirectory: true)
    }

    public static func ownsController(_ runningApp: URL?, in app: URL) -> Bool {
        guard let runningApp, runningApp.isFileURL else { return false }
        let expected = controllerURL(in: app.resolvingSymlinksInPath())
        return runningApp.resolvingSymlinksInPath().path == expected.path
    }

    public static func validateLocation(_ app: URL) throws {
        let path = app.standardizedFileURL.path
        guard app.pathExtension == "app", !path.hasPrefix("/Volumes/"),
              !path.contains("/AppTranslocation/"), !path.contains("/Contents/Applications/"),
              app.resolvingSymlinksInPath().path == path,
              FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path),
              FileManager.default.isWritableFile(atPath: path) else { throw UpdateError.unsupportedLocation }
    }

    public static func validateArchiveEntries(_ listing: String) throws {
        let entries = listing.split(whereSeparator: \.isNewline)
        guard !entries.isEmpty, entries.count < 100_000 else { throw UpdateError.invalidDownload }
        for entry in entries {
            let components = entry.split(separator: "/", omittingEmptySubsequences: false)
            guard !entry.hasPrefix("/"), !components.contains(".."), !entry.contains("\\"),
                  components.first == "Vela.app" || components.first == "__MACOSX" else {
                throw UpdateError.invalidDownload
            }
        }
    }

    public static func validateArchiveSummary(_ summary: String) throws {
        let pattern = try NSRegularExpression(pattern: #"(\d+) bytes uncompressed"#)
        guard let match = pattern.firstMatch(in: summary, range: NSRange(summary.startIndex..., in: summary)),
              let range = Range(match.range(at: 1), in: summary),
              let bytes = Int64(summary[range]), bytes > 0, bytes <= 1024 * 1024 * 1024 else {
            throw UpdateError.invalidDownload
        }
    }

    @discardableResult
    public static func validateBundle(_ app: URL, version: String, identity: UpdateSigningIdentity) throws -> BundleRelease {
        let release = try BundleRelease.read(from: app)
        guard release.shortVersion == version, release.channel != .prerelease else { throw UpdateError.invalidBundle }
        guard let bundle = Bundle(url: app), bundle.bundleIdentifier == "app.aiomni.awakepet",
              bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == version,
              bundle.executableURL?.lastPathComponent == "Vela" else { throw UpdateError.invalidBundle }
        guard let minimum = bundle.object(forInfoDictionaryKey: "LSMinimumSystemVersion") as? String else {
            throw UpdateError.invalidBundle
        }
        let parts = minimum.split(separator: ".").compactMap { Int($0) }
        guard (1...3).contains(parts.count), minimum.split(separator: ".").count == parts.count,
              ProcessInfo.processInfo.isOperatingSystemAtLeast(OperatingSystemVersion(
                majorVersion: parts[0], minorVersion: parts.count > 1 ? parts[1] : 0,
                patchVersion: parts.count > 2 ? parts[2] : 0)) else { throw UpdateError.invalidBundle }
        let root = app.resolvingSymlinksInPath().path + "/"
        let items = FileManager.default.enumerator(at: app, includingPropertiesForKeys: [.isSymbolicLinkKey])
        while let item = items?.nextObject() as? URL {
            if try item.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true {
                guard item.resolvingSymlinksInPath().path.hasPrefix(root) else { throw UpdateError.invalidBundle }
            }
        }
        try identity.validate(app)
        let controller = controllerURL(in: app)
        guard Bundle(url: controller)?.bundleIdentifier == "app.aiomni.awakepet.remoteviewer",
              Bundle(url: controller)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == version else {
            throw UpdateError.invalidBundle
        }
        guard try UpdateSigningIdentity.read(from: controller).certificateHash == identity.certificateHash else {
            throw UpdateError.invalidSignature
        }
        return release
    }

    private static func validateUpgrade(candidate: URL, destination: URL) throws -> (BundleRelease, UpdateSigningIdentity) {
        try validateLocation(destination)
        let identity = try UpdateSigningIdentity.read(from: destination)
        let current = try BundleRelease.read(from: destination)
        let incoming = try BundleRelease.read(from: candidate)
        guard incoming.upgrades(current),
              try validateBundle(candidate, version: incoming.shortVersion, identity: identity) == incoming else {
            throw UpdateError.invalidBundle
        }
        return (incoming, identity)
    }

    public static func validateHandoff(candidate: URL, destination: URL) throws {
        guard candidateDirectory(for: candidate) != nil else { throw UpdateError.invalidBundle }
        _ = try validateUpgrade(candidate: candidate, destination: destination)
    }

    @discardableResult
    public static func run(_ executable: String, _ arguments: [String]) throws -> String {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = pipe; process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw UpdateError.processFailed }
        return String(decoding: data, as: UTF8.self)
    }

    // The temporary updater waits for the ordinary app shutdown, including remote/display recovery.
    public static func install(candidate: URL, destination: URL, parentPID: Int32) throws {
        // After the readiness signal the helper owns the download, even on
        // timeout or verification failure. The rollback copy lives elsewhere.
        defer { discardCandidate(candidate) }
        let deadline = ProcessInfo.processInfo.systemUptime + 120
        while kill(parentPID, 0) == 0 {
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw UpdateError.appStillRunning }
            Thread.sleep(forTimeInterval: 0.2)
        }
        let (incoming, identity) = try validateUpgrade(candidate: candidate, destination: destination)
        let parent = destination.deletingLastPathComponent()
        let staged = parent.appendingPathComponent(".Vela-update-\(UUID().uuidString).app")
        do {
            try FileManager.default.copyItem(at: candidate, to: staged)
            guard try validateBundle(staged, version: incoming.shortVersion, identity: identity) == incoming else {
                throw UpdateError.invalidBundle
            }
        } catch {
            try? FileManager.default.removeItem(at: staged)
            throw error
        }
        try replaceApplication(staged: staged, destination: destination) { app in
            _ = try run("/usr/bin/open", ["-n", app.path])
        }
    }

    private static func candidateDirectory(for candidate: URL) -> URL? {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.resolvingSymlinksInPath()
        let name = candidate.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent
        let prefix = "Vela-update-"
        guard candidate.isFileURL, name.hasPrefix(prefix),
              let uuid = UUID(uuidString: String(name.dropFirst(prefix.count))),
              name == prefix + uuid.uuidString else { return nil }
        let directory = root.appendingPathComponent(name, isDirectory: true)
        let expected = directory.appendingPathComponent("extracted/Vela.app", isDirectory: true)
        guard candidate.resolvingSymlinksInPath().path == expected.path,
              let attributes = try? manager.attributesOfItem(atPath: directory.path),
              attributes[.type] as? FileAttributeType == .typeDirectory,
              (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
              (attributes[.posixPermissions] as? NSNumber)?.intValue == 0o700 else { return nil }
        return directory
    }

    public static func discardCandidate(_ candidate: URL) {
        guard let directory = candidateDirectory(for: candidate) else { return }
        try? FileManager.default.removeItem(at: directory)
    }

    static func replaceApplication(staged: URL, destination: URL, relaunch: (URL) throws -> Void) throws {
        func exchange() throws {
            let result = staged.withUnsafeFileSystemRepresentation { source in
                destination.withUnsafeFileSystemRepresentation { target in
                    renameatx_np(AT_FDCWD, source!, AT_FDCWD, target!, UInt32(RENAME_SWAP))
                }
            }
            guard result == 0 else { throw UpdateError.processFailed }
        }
        // Exchange both directories atomically: the installed path always contains a complete app.
        do { try exchange() }
        catch {
            try? FileManager.default.removeItem(at: staged)
            throw error
        }
        do { try relaunch(destination) }
        catch {
            // If rollback itself fails, retain the old app at the staged path for recovery.
            try exchange()
            try? FileManager.default.removeItem(at: staged)
            throw error
        }
        try? FileManager.default.removeItem(at: staged)
    }
}
