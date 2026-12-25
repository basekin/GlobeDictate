import AppKit

if let option = CommandLine.arguments.firstIndex(of: "--selftest") {
    guard CommandLine.arguments.count > option + 1 else {
        FileHandle.standardError.write(Data("usage: GlobeDictate --selftest <wav>\n".utf8))
        exit(2)
    }
    SelfTest.run(URL(fileURLWithPath: CommandLine.arguments[option + 1]))
}

MainActor.assumeIsolated { LaunchCheck.quitIfNotInstalled() }

guard SingleInstance.acquire() else {
    Log.app.notice("already running, exiting")
    exit(0)
}

let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
