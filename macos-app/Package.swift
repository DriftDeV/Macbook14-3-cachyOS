// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "MacBookCachyOS",
    platforms: [.macOS(.v13)],   // Ventura: l'ultimo macOS ufficiale per il MacBookPro14,3
    targets: [
        .executableTarget(name: "MacBookCachyOS", path: "Sources/MacBookCachyOS")
    ]
)
