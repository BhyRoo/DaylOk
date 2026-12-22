// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "DaylOk",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "DaylOk", targets: ["DaylOk"]),
    ],
    targets: [
        // Pure business core. Imports Foundation only.
        .target(name: "Domain"),

        // OOXML (.xlsx) writer with no third-party dependencies.
        .target(name: "XLSXKit"),

        // SQLite-backed implementations of the domain repository protocols.
        .target(name: "Persistence", dependencies: ["Domain"]),

        // Notifications, export, backup, DI container.
        .target(name: "Services", dependencies: ["Domain", "Persistence", "XLSXKit"]),

        // SwiftUI presentation layer.
        .target(name: "UI", dependencies: ["Domain", "Services"]),

        // Composition root / app entry point.
        .executableTarget(name: "DaylOk", dependencies: ["UI", "Services"]),

        .testTarget(name: "DomainTests", dependencies: ["Domain"]),
        .testTarget(name: "PersistenceTests", dependencies: ["Persistence", "Domain"]),
        .testTarget(name: "ExportTests", dependencies: ["XLSXKit", "Services", "Domain"]),
        .testTarget(name: "WorkflowTests", dependencies: ["Services", "Persistence", "Domain"]),
    ]
)
