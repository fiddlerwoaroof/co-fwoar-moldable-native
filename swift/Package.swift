// swift-tools-version: 5.10
// MoldableKit: moldable UIs drawn with a platform's own controls (see ../README.md).
//
//   MoldableCore     the pane tree, the core in JavaScriptCore (the framework's own code:
//                    pane trees and the command loop), the transport to a server, a session
//   MoldableSwiftUI  the SwiftUI port, for macOS and iOS: its frame manager and its panes
//   moldable-app     the generic app: open a server, list its UIs, draw them
//
// Built with Xcode's toolchain: DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test
import PackageDescription

let package = Package(
    name: "MoldableKit",
    // (14.5 and 17.5: what IrohLib needs, so an app may use both — MoldableIroh,
    // ../swift-iroh — though nothing here depends on it)
    platforms: [.macOS("14.5"), .iOS("17.5")],
    products: [
        .library(name: "MoldableCore", targets: ["MoldableCore"]),
        .library(name: "MoldableSwiftUI", targets: ["MoldableSwiftUI"]),
        .executable(name: "moldable-app", targets: ["MoldableApp"]),
    ],
    targets: [
        // the core's script is the one ../build.sh makes (a link to it, not a copy)
        .target(name: "MoldableCore", resources: [.copy("Resources/moldable-core.js")]),
        .target(name: "MoldableSwiftUI", dependencies: ["MoldableCore"]),
        .executableTarget(name: "MoldableApp", dependencies: ["MoldableCore", "MoldableSwiftUI"]),
        .testTarget(
            name: "MoldableKitTests", dependencies: ["MoldableCore", "MoldableSwiftUI"],
            resources: [.copy("Fixtures")]),
    ]
)
