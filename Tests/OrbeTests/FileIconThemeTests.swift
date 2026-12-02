import XCTest

@testable import Orbe

/// 名前からアイコンを引く規則——ファイルは名前の完全一致 → 拡張子（長い方が先）→ 汎用のファイル、フォルダは開閉ごとに名前の
/// 完全一致 → 汎用のフォルダ。大文字と小文字は区別しない。
///
/// 壊れると何が起きるか。`foo.test.ts` が `.ts` のアイコンになる・`package.json` が `.json` のアイコンになる・大文字を含む名前が
/// 汎用のアイコンへフォールバックする・フォルダを開いても閉じた姿のアイコンのまま残る。どれもエラーや警告は出ず、違うアイコンが
/// 表示されるだけになる。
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

  /// 名前の中の `.` のうち、前のものから見る（`test.ts` が `ts` より先）。`.env` のような先頭の `.` も拡張子の区切り。
  func testLongestExtensionWins() throws {
    let theme = try XCTUnwrap(theme)
    XCTAssertEqual(theme.icon(forFile: "foo.test.ts"), "typescript-test")
    XCTAssertEqual(theme.icon(forFile: "foo.ts"), "typescript")
    XCTAssertEqual(theme.icon(forFile: ".env"), "env")
  }

  /// 上流の対応表には大文字を含むキーがある。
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

  func testFolderIconFollowsOpenState() throws {
    let theme = try XCTUnwrap(theme)
    XCTAssertEqual(theme.icon(forFolder: "src", isOpen: false), "folder_src")
    XCTAssertEqual(theme.icon(forFolder: "src", isOpen: true), "folder_src_open")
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
