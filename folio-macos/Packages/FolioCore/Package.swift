// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "FolioCore",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "FolioCore",
            targets: ["FolioCore"]
        )
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.0.0")
    ],
    targets: [
        .target(
            name: "FolioCore",
            dependencies: [
                .product(name: "GRDB", package: "GRDB.swift")
            ],
            resources: [
                .copy("Database/Resources/schema_v1.sql")
            ]
        ),
        .testTarget(
            name: "FolioCoreTests",
            dependencies: ["FolioCore"]
        )
    ]
)
