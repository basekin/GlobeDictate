import Foundation
import GlobeDictateCore

extension LandMask {
    /// The map packaged with the app; nil, and logged, if it is missing or damaged.
    static func bundled() -> LandMask? {
        do {
            guard let url = Bundle.main.url(forResource: "land_mask", withExtension: "png") else {
                throw CocoaError(.fileNoSuchFile)
            }
            return try LandMask(pngData: Data(contentsOf: url))
        } catch {
            Log.app.error("land mask: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}
