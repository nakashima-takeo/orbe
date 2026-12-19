import Foundation
import XCTest

@testable import Orbe

/// 撮影道具（gallery と flow）の基底。撮る前に、ランループを 0.2 秒回して時間を進める（flow の手順には、この 0.2 秒の経過を
/// 前提にしたものが在る）。撮る画面にファイルのアイコンを出すため、同梱物のルートの下に、リポジトリの素材へのシンボリックリンクを作る
/// （ハーネスは同梱物のルートを毎テスト空のディレクトリへ設定し直す）。
@MainActor
class ShotTestCase: SnapshotTestCase {
  override func setUpWithError() throws {
    try super.setUpWithError()
    let resources = try XCTUnwrap(BundledResources.root, "同梱物の探索根が設定されていない")
    try FileManager.default.createSymbolicLink(
      at: resources.appendingPathComponent("file-icons"), withDestinationURL: Self.fileIcons)
    // Tree-sitter queries バンドルを同梱物ルートへ張ることで、静止画でも本物の構文彩色を検証する。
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

  /// リポジトリの `app/file-icons`。このファイル: <repo>/Tests/OrbeTests/Shots/ShotTestCase.swift。
  private static let fileIcons = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // Shots
    .deletingLastPathComponent()  // OrbeTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // repo root
    .appendingPathComponent("app/file-icons", isDirectory: true)
}
