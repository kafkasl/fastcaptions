// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LiveSubtitles",
    platforms: [.macOS(.v15)],
    dependencies: [.package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.8")],
    targets: [.executableTarget(
        name: "LiveSubtitles", dependencies: [.product(name: "FluidAudio", package: "FluidAudio")],
        path: ".", exclude: ["README.md", "Makefile", "demo.gif"])],
    swiftLanguageModes: [.v5]
)
