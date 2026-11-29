// swift-tools-version:6.0
import PackageDescription


let package = Package(
    name: "PicBench",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "PicCore", targets: ["PicCore"]),
        .executable(name: "PicBench", targets: ["PicBench"]),
    ],
    targets: [
        .target(name: "PicCore"),
        .executableTarget(name: "PicBench", dependencies: ["PicCore"]),
        // CLT 环境无 XCTest/swift-testing 运行时，用自建测试执行器
        .executableTarget(name: "PicTestRunner", dependencies: ["PicCore"]),
    ],
    swiftLanguageModes: [.v5]
)
