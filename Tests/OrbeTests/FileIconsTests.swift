import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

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

  func testBundledFileIconsAreReadable() {
    BundledResources.root = repoRoot().appendingPathComponent("app", isDirectory: true)
    XCTAssertNotNil(FileIcons.image(forFile: "a.swift", .mocha))
    XCTAssertNotNil(FileIcons.image(forFile: "a.swift", .latte))
  }

  private func repoRoot() -> URL {
    URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  }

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
