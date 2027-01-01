// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "OrbeRemoteClient",
  platforms: [.macOS("15.7"), .iOS("27.0")],
  products: [
    .library(name: "OrbeRemoteClient", targets: ["OrbeRemoteClient"])
  ],
  dependencies: [
    .package(path: "../OrbeRemoteWire")
  ],
  targets: [
    .target(
      name: "OrbeRemoteClient",
      dependencies: [.product(name: "OrbeRemoteWire", package: "OrbeRemoteWire")],
      swiftSettings: [.swiftLanguageMode(.v6)]
    )
  ]
)
