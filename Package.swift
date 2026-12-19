// swift-tools-version: 6.0

import PackageDescription

let package = Package(
  name: "CaffeeEngine",
  platforms: [
    .macOS(.v14)
  ],
  products: [
    .library(
      name: "CaffeeEngine",
      targets: ["CaffeeEngine"]
    )
  ],
  targets: [
    .target(
      name: "CaffeeEngine",
      path: "Caffee/Engine"
    ),
    .testTarget(
      name: "CaffeeEngineTests",
      dependencies: ["CaffeeEngine"],
      path: "CaffeeEngineTests"
    ),
  ]
)
