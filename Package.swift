// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "GlobeDictate",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "GlobeDictateCore", targets: ["GlobeDictateCore"]),
        .executable(name: "GlobeDictate", targets: ["GlobeDictate"]),
    ],
    targets: [
        .target(name: "GlobeDictateCore"),
        .target(name: "ObjCExceptions"),
        .executableTarget(
            name: "GlobeDictate",
            dependencies: ["GlobeDictateCore", "ObjCExceptions"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "GlobeDictateCoreTests",
            dependencies: ["GlobeDictateCore"]
        ),
        .testTarget(
            name: "GlobeDictateTests",
            dependencies: ["GlobeDictate", "GlobeDictateCore", "ObjCExceptions"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
