import AppKit
import RemoteRTC
import VelaLocalization

if CommandLine.arguments.contains("--check-bundle-resources") {
    guard Localization.hasBundledCatalog else {
        fputs("Vela Connect bundle resource check failed\n", stderr)
        exit(1)
    }
    print("PASS: Vela Connect loaded its embedded catalog")
    exit(0)
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    if CommandLine.arguments.contains("--viewport-test") {
        app.setActivationPolicy(.accessory)
        exit(runRemoteViewportChecks() ? 0 : 1)
    }
    let delegate = RemoteViewerApplication()
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    withExtendedLifetime(delegate) { app.run() }
}
