// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "OrbeRemoteWire",
  platforms: [.macOS("15.7"), .iOS("27.0")],
  products: [
    .library(name: "OrbeRemoteWire", targets: ["OrbeRemoteWire"])
  ],
  targets: [
    .target(
      name: "OrbeRemoteWire",
      swiftSettings: [.swiftLanguageMode(.v6)]
    )
  ]
)
