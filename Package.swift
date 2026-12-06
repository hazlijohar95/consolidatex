// swift-tools-version: 6.0
import PackageDescription

var dependencies: [Package.Dependency] = []
var targets: [Target] = [
    .target(name: "CXattr"),
    .target(name: "AccCore", dependencies: [.target(name: "CXattr", condition: .when(platforms: [.linux]))]),
    .executableTarget(name: "acc", dependencies: ["AccCore"]),
    .testTarget(name: "AccCoreTests", dependencies: ["AccCore"]),
]
// The menu bar app is AppKit and SwiftUI; acc and its core also build on Linux.
#if os(macOS)
dependencies.append(.package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1"))
targets.append(.executableTarget(
    name: "Consolidatex",
    dependencies: ["AccCore", .product(name: "Sparkle", package: "Sparkle")],
    // script/bundle puts Sparkle.framework in Contents/Frameworks.
    linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
))
#endif

let package = Package(
    name: "acc",
    platforms: [.macOS(.v13)],
    dependencies: dependencies,
    targets: targets
)
