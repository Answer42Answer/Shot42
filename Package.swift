// swift-tools-version: 5.10
import PackageDescription
let package = Package(
    name: "SafeShot",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "SafeShot", targets: ["SafeShot"])],
    targets: [
        .target(name: "Pixels"),
        .executableTarget(name: "SafeShot", dependencies: ["Pixels"]),
        .testTarget(name: "NativeTests", dependencies: ["SafeShot","Pixels"])
    ]
)
