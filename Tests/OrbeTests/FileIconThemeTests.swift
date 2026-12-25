import XCTest

@testable import Orbe

final class FileIconThemeTests: OrbeTestCase {
  private let theme = FileIconTheme(
    json: Data(
      """
      {
        "file": "_file",
        "folder": "_folder",
        "folderExpanded": "_folder_open",
        "fileNames": { "package.json": "package-json", "README.md": "readme" },
        "fileExtensions": { "json": "json", "ts": "typescript", "test.ts": "typescript-test", "env": "env" },
        "folderNames": { "src": "folder_src", "META-INF": "folder_config" },
        "folderNamesExpanded": { "src": "folder_src_open", "META-INF": "folder_config_open" }
      }
      """.utf8))

  func testFileNameTakesPrecedenceOverExtension() throws {
    let theme = try XCTUnwrap(theme)
    XCTAssertEqual(theme.icon(forFile: "package.json"), "package-json")
    XCTAssertEqual(theme.icon(forFile: "tsconfig.json"), "json")
  }

  func testLongestExtensionWins() throws {
    let theme = try XCTUnwrap(theme)
    XCTAssertEqual(theme.icon(forFile: "foo.test.ts"), "typescript-test")
    XCTAssertEqual(theme.icon(forFile: "foo.ts"), "typescript")
    XCTAssertEqual(theme.icon(forFile: ".env"), "env")
  }

  func testLookupIgnoresCase() throws {
    let theme = try XCTUnwrap(theme)
    XCTAssertEqual(theme.icon(forFile: "readme.md"), "readme")
    XCTAssertEqual(theme.icon(forFile: "Main.TS"), "typescript")
  }

  func testUnmatchedNameFallsBackToGenericFile() throws {
    let theme = try XCTUnwrap(theme)
    XCTAssertEqual(theme.icon(forFile: "NOTICE"), "_file")
    XCTAssertEqual(theme.icon(forFile: "a.unknown"), "_file")
  }

  func testFolderLookupIgnoresCase() throws {
    let theme = try XCTUnwrap(theme)
    XCTAssertEqual(theme.icon(forFolder: "Src", isOpen: false), "folder_src")
    XCTAssertEqual(theme.icon(forFolder: "meta-inf", isOpen: true), "folder_config_open")
  }

  func testUnmatchedFolderFallsBackToGenericFolder() throws {
    let theme = try XCTUnwrap(theme)
    XCTAssertEqual(theme.icon(forFolder: "editor", isOpen: false), "_folder")
    XCTAssertEqual(theme.icon(forFolder: "editor", isOpen: true), "_folder_open")
  }
}
