// swift-tools-version: 6.2
import PackageDescription

let ghosttyKitRelease = "ghostty-1.4.0-mortise.1"
let ghosttyKitChecksum = "5ad2910a5ff5475e378af8daa10ff0250d28e24b70f3cf2e844c60c7dab7f21e"

let package = Package(
  name: "ClaudeMortise",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "ClaudeMortise", targets: ["ClaudeMortise"]),
    .library(name: "ClaudeMortiseTool", targets: ["ClaudeMortiseTool"]),
    .library(name: "GhosttyKit", targets: ["GhosttyKit", "GhosttyKitLinking"]),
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
  ]
)
