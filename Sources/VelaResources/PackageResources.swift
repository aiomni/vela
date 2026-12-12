import Foundation

package enum PackageResources {
    package static func isEmbedded(_ bundle: Bundle?, in owner: Bundle = .main) -> Bool {
        guard owner.bundleURL.pathExtension.lowercased() == "app",
              let root = owner.resourceURL, let bundle else { return false }
        // Foundation may spell the same temporary directory as /var or /private/var.
        let parent = bundle.bundleURL.resolvingSymlinksInPath().deletingLastPathComponent()
        return parent.path == root.resolvingSymlinksInPath().path
    }

    // SwiftPM's generated accessor can terminate the process when the build tree
    // is gone. Evaluate it only for unbundled tools and package tests.
    package static func bundle(named name: String, in owner: Bundle = .main,
                               development: @autoclosure () -> Bundle) -> Bundle? {
        guard owner.bundleURL.pathExtension.lowercased() == "app" else { return development() }
        guard let root = owner.resourceURL else { return nil }
        return Bundle(url: root.appendingPathComponent(name + ".bundle", isDirectory: true))
    }
}
