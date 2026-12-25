import Foundation
import XCTest

@testable import Orbe

@MainActor
class ShotTestCase: SnapshotTestCase {
  override func setUpWithError() throws {
    try super.setUpWithError()
    let resources = try XCTUnwrap(BundledResources.root, "同梱物の探索根が設定されていない")
    try FileManager.default.createSymbolicLink(
      at: resources.appendingPathComponent("file-icons"), withDestinationURL: Self.fileIcons)
    let bundleDir = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
    if let items = try? FileManager.default.contentsOfDirectory(
      at: bundleDir, includingPropertiesForKeys: nil)
    {
      for item in items
      where item.pathExtension == "bundle"
        && (item.lastPathComponent.hasPrefix("TreeSitter")
          || item.lastPathComponent == "Orbe_OrbeEditorCore.bundle")
      {
        try FileManager.default.createSymbolicLink(
          at: resources.appendingPathComponent(item.lastPathComponent), withDestinationURL: item)
      }
    }
  }

  override func settleBeforeCapture() {
    RunLoop.current.run(until: Date().addingTimeInterval(0.2))
  }

  private static let fileIcons = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .appendingPathComponent("app/file-icons", isDirectory: true)
}
