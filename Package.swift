// swift-tools-version: 6.2
import PackageDescription

let ghosttyKitRelease = "ghostty-1.4.0-mortise.2"
let ghosttyKitChecksum = "efdd1d74b896e8e43a8e43bb1b3210dc9da3efd98ccd59266a9dc56863d53598"

let package = Package(
  name: "ClaudeMortise",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "ClaudeMortise", targets: ["ClaudeMortise"]),
    .library(name: "ClaudeMortiseTool", targets: ["ClaudeMortiseTool"]),
    .library(name: "GhosttyKit", targets: ["GhosttyKit", "GhosttyKitLinking"]),
    .library(name: "ClaudeMortiseTerminal", targets: ["ClaudeMortiseTerminal"]),
    .library(name: "ClaudeMortiseHeadless", targets: ["ClaudeMortiseHeadless"]),
  ],
  dependencies: [
    .package(url: "https://github.com/apple/swift-argument-parser", from: "1.5.0"),
    .package(url: "https://github.com/pointfreeco/swift-clocks", from: "1.0.0"),
    .package(url: "https://github.com/pointfreeco/swift-concurrency-extras", from: "1.3.0"),
    .package(url: "https://github.com/pointfreeco/swift-dependencies", from: "1.9.0"),
  ],
  targets: [
    .target(
      name: "ClaudeMortise",
      dependencies: [
        .product(name: "ConcurrencyExtras", package: "swift-concurrency-extras"),
        .product(name: "Dependencies", package: "swift-dependencies"),
      ],
      resources: [
        .copy("Resources/zmx"),
        .copy("Resources/ghostty"),
        .copy("Resources/terminfo"),
      ]
    ),
    .target(
      name: "ClaudeMortiseTool",
      dependencies: [
        "ClaudeMortise",
        .product(name: "ArgumentParser", package: "swift-argument-parser"),
      ]
    ),
    .target(
      name: "ClaudeMortiseTerminal",
      dependencies: ["ClaudeMortise", "GhosttyKit", "GhosttyKitLinking"],
      swiftSettings: [.defaultIsolation(MainActor.self)]
    ),
    .target(
      name: "ClaudeMortiseHeadless",
      dependencies: [
        "ClaudeMortise",
        .product(name: "Dependencies", package: "swift-dependencies"),
      ]
    ),
    .target(
      name: "GhosttyKitLinking",
      linkerSettings: [.linkedFramework("Carbon"), .linkedLibrary("c++")]
    ),
    .binaryTarget(
      name: "GhosttyKit",
      url:
        "https://github.com/ObserverMoment/claude-code-mortise/releases/download/\(ghosttyKitRelease)/GhosttyKit.xcframework.zip",
      checksum: ghosttyKitChecksum
    ),
    .testTarget(
      name: "ClaudeMortiseTests",
      dependencies: ["ClaudeMortise", .product(name: "Clocks", package: "swift-clocks")]
    ),
    .testTarget(name: "ClaudeMortiseToolTests", dependencies: ["ClaudeMortiseTool"]),
    .testTarget(
      name: "ClaudeMortiseHeadlessTests",
      dependencies: ["ClaudeMortiseHeadless"],
      resources: [.copy("Fixtures")]
    ),
  ]
)
