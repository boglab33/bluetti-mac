// swift-tools-version: 5.9
// Bluetti Monitor for macOS: a menu bar app for Bluetti power stations.
//
// BluettiCore (protocol, register maps, state, history) uses Foundation, plus
// CryptoKit on macOS or swift-crypto on Linux for the BLE encryption handshake,
// so it builds and tests on Linux too. BluettiMonitor is the macOS app.

import PackageDescription

var dependencies: [Package.Dependency] = []
var coreDependencies: [Target.Dependency] = []

#if !os(macOS)
dependencies.append(.package(url: "https://github.com/apple/swift-crypto.git", "3.0.0"..<"6.0.0"))
coreDependencies.append(.product(name: "Crypto", package: "swift-crypto"))
#endif

var targets: [Target] = [
    .target(name: "BluettiCore", dependencies: coreDependencies),
    .testTarget(name: "BluettiCoreTests", dependencies: ["BluettiCore"]),
]

#if os(macOS)
targets.append(.executableTarget(name: "BluettiMonitor", dependencies: ["BluettiCore"]))
#endif

let package = Package(
    name: "BluettiMonitor",
    platforms: [.macOS(.v14)],
    dependencies: dependencies,
    targets: targets
)
