// swift-tools-version: 5.10
// MoldableIroh: a moldable server reached over Iroh (see ../README.md) — HTTP/1.1 carried
// on one Iroh stream per request, to the server's `co.fwoar.moldable-native.iroh`. A
// package of its own, so that MoldableKit (../swift) depends on nothing: only an app
// that wants Iroh brings in IrohLib, a prebuilt framework of about 40 MB.
//
// Built with Xcode's toolchain: ./swift.sh build | test
import PackageDescription

let package = Package(
    name: "MoldableIroh",
    platforms: [.macOS("14.5"), .iOS("17.5")],
    products: [
        .library(name: "MoldableIroh", targets: ["MoldableIroh"])
    ],
    dependencies: [
        .package(path: "../swift"),
        // the Swift binding of iroh-ffi; the same release as the server's Kotlin one
        .package(url: "https://github.com/n0-computer/iroh-ffi", exact: "1.2.0"),
    ],
    targets: [
        .target(
            name: "MoldableIroh",
            dependencies: [
                .product(name: "MoldableCore", package: "swift"),
                .product(name: "IrohLib", package: "iroh-ffi"),
            ]),
        .testTarget(name: "MoldableIrohTests", dependencies: ["MoldableIroh"]),
    ]
)
