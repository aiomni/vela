import Foundation
import RemoteServer
import VelaLocalization
import VelaResources

enum AppResources {
    static let assets = PackageResources.bundle(named: "Vela_Vela", development: .module)

    private enum ResourceError: Error {
        case catalog, webClient, shaders
    }

    @MainActor
    static func checkBundle() throws {
        guard Localization.hasBundledCatalog else { throw ResourceError.catalog }
        guard RemoteHostService.hasBundledWebClient else { throw ResourceError.webClient }
        guard let assets, PackageResources.isEmbedded(assets),
              let materials = assets.url(forResource: "Materials", withExtension: "metal", subdirectory: "Assets"),
              let ring = assets.url(forResource: "StarRing", withExtension: "metal", subdirectory: "Assets"),
              try !Data(contentsOf: materials).isEmpty, try !Data(contentsOf: ring).isEmpty else {
            throw ResourceError.shaders
        }
        _ = try PetGeometry.load()
        _ = try StarRingLightPaths.loadGlints()
        for style in PetControlIconStyle.allCases {
            for icon in PetControlIcon.previewIcons + [.agentOff, .powerOff] {
                _ = style.image(icon)
            }
        }
    }
}
