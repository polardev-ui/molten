// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "MoltenVMApp",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(
            name: "MoltenVMApp",
            path: "Sources/MoltenVMApp"
        )
    ],
    swiftLanguageModes: [.v5]
)
