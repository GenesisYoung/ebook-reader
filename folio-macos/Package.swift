// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "FolioWorkspace",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(
            name: "Folio",
            targets: ["Folio"]
        )
    ],
    dependencies: [
        .package(path: "Packages/FolioCore")
    ],
    targets: [
        .executableTarget(
            name: "Folio",
            dependencies: [
                .product(name: "FolioCore", package: "FolioCore")
            ],
            path: "Folio",
            exclude: [
                "Info.plist",
                "Folio.entitlements",
                "Reader/FolioInvert.ci.metal",
                "Resources"
            ]
        ),
        .testTarget(
            name: "FolioTests",
            dependencies: [
                "Folio",
                .product(name: "FolioCore", package: "FolioCore")
            ],
            path: "FolioTests"
        )
    ]
)
