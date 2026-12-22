import XCTest

@testable import Orbe

/// パスで届くローカルファイルも URL と同じ判定を通り、URL の書式としては解釈しない。
extension UntrustedLinkTests {
  /// `#`・`?`・`%`・空白を含む名前も、そのままのファイル名として開く。
  func testLocalPathTreatsURLSyntaxAsFileName() throws {
    for name in ["plain.txt", "a b.txt", "a#L10.txt", "a?b.txt", "100%.txt", "日本語.txt"] {
      let file = try makeFile(name)
      XCTAssertEqual(
        UntrustedLink(localPath: file.path).decision, .allow(.text(canonical(file))), name)
    }
  }

  func testLocalPathSharesFileRulesWithFileURL() throws {
    let script = try makeFile("a.webloc")
    let workspace = try makeFile("a.code-workspace", Data("{}\n".utf8))
    let folder = try makeDirectory("folder")
    XCTAssertEqual(UntrustedLink(localPath: script.path).decision, .block(.unsafeFile))
    XCTAssertEqual(
      UntrustedLink(localPath: folder.path).decision, .allow(.folder(canonical(folder))))
    XCTAssertEqual(
      UntrustedLink(localPath: folder.path + "/absent.txt").decision, .block(.inaccessibleFile))

    let link = UntrustedLink(localPath: folder.path + "/../a.code-workspace")
    XCTAssertEqual(link.decision, .confirm(canonical(workspace)))
    XCTAssertEqual(
      link.displayString(for: link.decision), canonical(workspace).path, "確認では実体のパスを見せる")
  }

  /// 不可視文字を含むパスは、実在するファイルの名前でも開かず、表示とコピーでは可視化する。
  func testLocalPathWithUnsafeCharactersIsBlockedAndVisualized() throws {
    let file = try makeFile("a\u{202E}b.txt")
    let link = UntrustedLink(localPath: file.path)
    XCTAssertEqual(link.decision, .block(.unsafeCharacters))
    XCTAssertTrue(link.displayString(for: link.decision).hasSuffix("a\\u{202E}b.txt"))
    XCTAssertTrue(link.copyString.hasSuffix("a\\u{202E}b.txt"))
  }

  func testRelativeLocalPathIsMalformed() {
    XCTAssertEqual(UntrustedLink(localPath: "a.txt").decision, .block(.malformed))
    XCTAssertEqual(UntrustedLink(localPath: "").decision, .block(.malformed))
  }
}
