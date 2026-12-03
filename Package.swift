// swift-tools-version: 5.9
// Bluetti Monitor for macOS: a menu bar app for Bluetti power stations.
//
// BluettiCore (protocol, register maps, state, history) uses only Foundation,
// so it builds and tests on Linux too. BluettiMonitor is the macOS app.

import PackageDescription

var targets: [Target] = [
    .target(name: "BluettiCore"),
    .testTarget(name: "BluettiCoreTests", dependencies: ["BluettiCore"]),
]

#if os(macOS)
targets.append(.executableTarget(name: "BluettiMonitor", dependencies: ["BluettiCore"]))
#endif

let package = Package(
    name: "BluettiMonitor",
    platforms: [.macOS(.v14)],
    targets: targets
)
