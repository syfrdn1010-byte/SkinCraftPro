// swift-tools-version: 5.10
// SkinCraft Pro — Native macOS Apple Silicon Portrait & Skin Retouching Studio

import PackageDescription

let package = Package(
    name: "SkinCraftPro",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(
            name: "SkinCraftPro",
            targets: ["SkinCraftPro"]
        )
    ],
    targets: [
        .executableTarget(
            name: "SkinCraftPro",
            path: "Sources/SkinCraftPro",
            resources: [
                .process("Shaders")
            ],
            swiftSettings: [
                .unsafeFlags(["-O"], .when(configuration: .release))
            ],
            linkerSettings: [
                .linkedFramework("Metal"),
                .linkedFramework("MetalKit"),
                .linkedFramework("Vision"),
                .linkedFramework("CoreImage"),
                .linkedFramework("AppKit"),
                .linkedFramework("Accelerate"),
                .linkedFramework("UniformTypeIdentifiers")
            ]
        )
    ]
)
