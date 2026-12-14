// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Eddeh",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "Eddeh",
            path: "Sources/Eddeh",
            linkerSettings: [
                .linkedFramework("Carbon"),
                // Translation exists from macOS 14.4; Eddeh runs on 13.
                .unsafeFlags(["-Xlinker", "-weak_framework", "-Xlinker", "Translation"]),
            ]
        ),
    ]
)
