// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "MailCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "MailCore", targets: ["MailCore"])],
    targets: [
        .target(name: "MailCore"),
        .testTarget(name: "MailCoreTests", dependencies: ["MailCore"]),
    ]
)
