// swift-tools-version: 5.10
import PackageDescription
let package = Package(
    name: "Shot42",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "Shot42", targets: ["SafeShot"])],
    targets: [
        .target(name: "Pixels"),
        .binaryTarget(
            name: "Sparkle",
            url: "https://github.com/sparkle-project/Sparkle/releases/download/2.11.0/Sparkle-for-Swift-Package-Manager.zip",
            checksum: "f5328479d1cc4474e22ee872b4bba05f1db736490aedf9edfa50cf07f98a6c15"
        ),
        .executableTarget(
            name: "SafeShot", dependencies: ["Pixels", "Sparkle"],
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),
        .testTarget(name: "NativeTests", dependencies: ["SafeShot","Pixels"])
    ]
)
