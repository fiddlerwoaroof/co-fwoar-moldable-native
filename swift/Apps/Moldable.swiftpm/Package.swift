// swift-tools-version: 5.10
// The generic iOS app (the Mac's is the moldable-app executable): open a moldable server,
// list its UIs, draw them, and read them offline. An app package: Xcode opens it, and
//   ../../swift.sh xcodebuild -scheme Moldable -destination 'generic/platform=iOS Simulator' build
// builds it (from this directory).
//
// The bundle identifier and team are placeholders: set your own to sign it for a device.

import AppleProductTypes
import PackageDescription

let package = Package(
    name: "Moldable",
    platforms: [.iOS("17.5")],
    products: [
        .iOSApplication(
            name: "Moldable",
            targets: ["AppModule"],
            bundleIdentifier: "com.example.Moldable",
            displayVersion: "0.1",
            bundleVersion: "1",
            accentColor: .presetColor(.indigo),
            supportedDeviceFamilies: [.phone, .pad],
            supportedInterfaceOrientations: [
                .portrait, .landscapeRight, .landscapeLeft, .portraitUpsideDown(.when(deviceFamilies: [.pad])),
            ],
            appCategory: .productivity,
            additionalInfoPlistContentFilePath: "Info.plist"
        )
    ],
    dependencies: [.package(name: "MoldableKit", path: "../..")],
    targets: [
        .executableTarget(
            name: "AppModule",
            dependencies: [
                .product(name: "MoldableCore", package: "MoldableKit"),
                .product(name: "MoldableSwiftUI", package: "MoldableKit"),
            ],
            path: "Sources")
    ]
)
