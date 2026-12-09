// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "TVRemote",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "TVRemote", targets: ["TVRemote"])],
    targets: [.executableTarget(name: "TVRemote")]
)
