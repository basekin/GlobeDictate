import Testing
@testable import GlobeDictateCore

@Suite struct LaunchLocationTests {
    private func location(_ path: String, images: Set<String> = []) -> LaunchLocation {
        LaunchLocation(bundlePath: path) { images.contains($0) }
    }

    @Test func ordinaryFoldersAreFine() {
        #expect(location("/Applications/GlobeDictate.app") == .allowed)
        #expect(location("/Users/a/Applications/GlobeDictate.app") == .allowed)
        #expect(location("/Users/a/Volumes/Globe Dictate/GlobeDictate.app", images: ["/Volumes/Globe Dictate"]) == .allowed)
    }

    @Test func translocatedAppIsFound() {
        let path = "/private/var/folders/ab/x/X/AppTranslocation/0D-1/d/GlobeDictate.app"
        #expect(location(path) == .translocated)
        #expect(location("/Users/a/AppTranslocation notes/GlobeDictate.app") == .allowed)
    }

    @Test func diskImageIsToldFromAnExternalDrive() {
        let image = "/Volumes/Globe Dictate"
        #expect(location("\(image)/GlobeDictate.app", images: [image]) == .diskImage)
        #expect(location("/Volumes/SSD/Apps/GlobeDictate.app", images: [image]) == .allowed)
    }
}
