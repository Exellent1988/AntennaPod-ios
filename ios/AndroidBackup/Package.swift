// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "AndroidBackup",
    platforms: [.iOS(.v17), .macOS(.v13)],
    products: [.library(name: "AndroidBackup", targets: ["AndroidBackup"])],
    targets: [
        .systemLibrary(name: "CSQLite", pkgConfig: "sqlite3"),
        .target(name: "AndroidBackup", dependencies: ["CSQLite"]),
        .testTarget(name: "AndroidBackupTests", dependencies: ["AndroidBackup", "CSQLite"])
    ]
)
