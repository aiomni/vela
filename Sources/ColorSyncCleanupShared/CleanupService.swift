import CryptoKit
import Foundation
import Security
import ServiceManagement

@objc(VelaColorSyncCleanupProtocol)
public protocol ColorSyncCleanupProtocol {
    func unregister(_ uuid: String, reply: @escaping (Bool) -> Void)
}

public enum CleanupService {
    public static let hostID = "app.aiomni.awakepet"
    public static let identifier = "app.aiomni.awakepet.colorsync-cleanup"
    public static var daemon: SMAppService { .daemon(plistName: identifier + ".plist") }

    // Both bundled executables must use the same leaf, including local development builds.
    public static func requirement(for identifier: String) -> String? {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var details: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &details) == errSecSuccess,
              let certificates = (details as NSDictionary?)?[kSecCodeInfoCertificates] as? [SecCertificate],
              let leaf = certificates.first else { return nil }
        let fingerprint = Insecure.SHA1.hash(data: SecCertificateCopyData(leaf) as Data)
            .map { String(format: "%02x", $0) }.joined()
        return "identifier \"\(identifier)\" and certificate leaf = H\"\(fingerprint)\""
    }
}
