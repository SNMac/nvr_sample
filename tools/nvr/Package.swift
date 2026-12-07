// swift-tools-version: 6.0
import PackageDescription

// Mac mini 시연 도구. 외부 패키지 없이 macOS 기본 프레임워크만 쓴다(ADR 0007).
let package = Package(
    name: "nvr",
    platforms: [.macOS(.v15)],
    targets: [
        .target(name: "NVRKit"),
        .executableTarget(name: "nvr", dependencies: ["NVRKit"]),
        .testTarget(name: "NVRKitTests", dependencies: ["NVRKit"]),
    ]
)
