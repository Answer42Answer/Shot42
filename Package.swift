// swift-tools-version: 5.10
import PackageDescription
let package = Package(
    name: "Shot42",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "Shot42", targets: ["SafeShot"])],
    targets: [
        .target(name: "Pixels"),
        .executableTarget(name: "SafeShot", dependencies: ["Pixels"]),
        .testTarget(name: "NativeTests", dependencies: ["SafeShot","Pixels"])
    ]
)
