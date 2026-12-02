import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `FileIcons` が返す画像——外観に追従する画像は、描くときの外観が Dark なら Mocha、Light なら Latte の絵を描く。
/// アイコンの素材（`file-icons/`）は同梱物のルート（`BundledResources.root`）から読み、ルートを差し替えるとすぐに反映される。
/// 同梱する本物の素材（`app/file-icons/`）を読んでも、両方の配色の画像を引ける。
///
/// 壊れると何が起きるか。外観を切り替えても AppKit の行（開いているファイル・Changes・検索結果）のアイコンだけ前の配色の
/// まま残る。画面をテストの中で描いて PNG に書き出す確認の仕組み（flow と gallery。テストごとに
/// `BundledResources.root` へ別のディレクトリを設定し直す）では、最初のルートで読んだ結果をキャッシュして使い回すと、
/// 続けて実行した 2 本目以降のテストの PNG からアイコンが黙って消える。
@MainActor
final class FileIconsTests: OrbeTestCase {
  private static let mocha = [255, 0, 0]
  private static let latte = [0, 0, 255]

  func testAdaptiveImageDrawsMochaInDarkAndLatteInLight() throws {
    BundledResources.root = try makeFileIcons(named: "app")
    let image = try XCTUnwrap(FileIcons.adaptiveImage(forFile: "a.txt"))
    XCTAssertEqual(try centerColor(of: image, in: .darkAqua), Self.mocha)
    XCTAssertEqual(try centerColor(of: image, in: .aqua), Self.latte)
  }

  /// ルートを差し替えるたびに読み直す。素材の無いルート（`swift run` や、テストでの既定の状態）ではアイコンを出さない。
  func testSwappingRootReloadsIcons() throws {
    let app = try makeFileIcons(named: "app")
    let empty = TestScratch.caseDir.appendingPathComponent("empty", isDirectory: true)
    BundledResources.root = empty
    XCTAssertNil(FileIcons.image(forFile: "a.txt", .mocha))
    BundledResources.root = app
    XCTAssertNotNil(FileIcons.image(forFile: "a.txt", .mocha))
    BundledResources.root = empty
    XCTAssertNil(FileIcons.image(forFile: "a.txt", .mocha))
  }

  /// 同梱する本物の素材（`app/file-icons/`。ビルドがそのまま `Contents/Resources/file-icons` へコピーする）から、対応表を読んで
  /// 両方の配色の画像を引ける。生成スクリプトの書く対応表や置き場所と、Swift 側の読み方が食い違うと、すべての画面のファイルと
  /// フォルダのアイコンが黙って消える。
  func testBundledFileIconsAreReadable() {
    BundledResources.root = repoRoot().appendingPathComponent("app", isDirectory: true)
    XCTAssertNotNil(FileIcons.image(forFile: "a.swift", .mocha))
    XCTAssertNotNil(FileIcons.image(forFile: "a.swift", .latte))
  }

  /// このファイル: <repo>/Tests/OrbeTests/...swift → 3 階層上が repo root。
  private func repoRoot() -> URL {
    URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  }

  /// 汎用のファイルのアイコンだけを、Mocha は赤・Latte は青の塗りで置いた同梱物のルート。
  private func makeFileIcons(named name: String) throws -> URL {
    let root = TestScratch.caseDir.appendingPathComponent(name, isDirectory: true)
    let icons = root.appendingPathComponent("file-icons", isDirectory: true)
    try write(
      #"""
      {"file": "_file", "fileNames": {}, "fileExtensions": {}, "folder": "_folder",
       "folderExpanded": "_folder_open", "folderNames": {}, "folderNamesExpanded": {}}
      """#,
      to: icons.appendingPathComponent("theme.json"))
    for (flavor, fill) in [("mocha", "#ff0000"), ("latte", "#0000ff")] {
      try write(
        """
        <svg xmlns="http://www.w3.org/2000/svg" width="16" height="16" viewBox="0 0 16 16">\
        <rect width="16" height="16" fill="\(fill)"/></svg>
        """,
        to: icons.appendingPathComponent("\(flavor)/_file.svg"))
    }
    return root
  }

  private func write(_ text: String, to url: URL) throws {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
  }

  /// `image` を外観 `appearance` で 16×16 の画素に描いたときの中央の色（sRGB の 0〜255）。
  private func centerColor(of image: NSImage, in appearance: NSAppearance.Name) throws -> [Int] {
    let bitmap = try XCTUnwrap(
      NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 16, pixelsHigh: 16, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0))
    NSAppearance(named: appearance)?.performAsCurrentDrawingAppearance {
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
      image.draw(in: NSRect(x: 0, y: 0, width: 16, height: 16))
      NSGraphicsContext.restoreGraphicsState()
    }
    let color = try XCTUnwrap(bitmap.colorAt(x: 8, y: 8)?.usingColorSpace(.sRGB))
    return [color.redComponent, color.greenComponent, color.blueComponent].map {
      Int(($0 * 255).rounded())
    }
  }
}
