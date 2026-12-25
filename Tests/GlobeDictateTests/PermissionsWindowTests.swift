import AppKit
import Testing
@testable import GlobeDictate

/// Puts the real window on the screen for a moment; never asks for a permission.
@MainActor
@Suite(.serialized)
final class PermissionsWindowTests {
    private var granted: Set<Permission> = []
    private lazy var window = PermissionsWindow(isGranted: { self.granted.contains($0) })

    init() {
        _ = NSApplication.shared
    }

    @Test func closesOnceTheLastPermissionIsGranted() async {
        var reports: [Permission] = []
        window.onGranted = { reports.append($0) }
        window.show()
        #expect(window.isVisible)
        granted = [.microphone]
        #expect(await eventually { reports == [.microphone] })
        #expect(window.isVisible)
        granted = [.microphone, .accessibility]
        #expect(await eventually { !self.window.isVisible })
        #expect(reports == [.microphone, .accessibility])
    }

    @Test func staysOpenWhenOpenedWithEverythingGranted() async throws {
        granted = [.microphone, .accessibility]
        window.show()
        try await Task.sleep(for: .seconds(1.3))
        #expect(window.isVisible)
        window.close()
        #expect(!window.isVisible)
    }
}
