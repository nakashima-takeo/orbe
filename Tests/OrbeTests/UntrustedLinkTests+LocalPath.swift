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

  /// ワークスペースとして開きうる名前は、テキストとして読める中身でも確認を挟む。
  func testLocalPathThatMayOpenAsWorkspaceRequiresConfirmation() throws {
    for name in ["..code-workspace", "a.CODE-WORKSPACE", "a.txt "] {
      let file = try makeFile(name, Data("{}\n".utf8))
      XCTAssertEqual(UntrustedLink(localPath: file.path).decision, .confirm(canonical(file)), name)
    }
  }

  /// パスで届く HTML は、ブラウザではなくテキストとして開く。
  func testLocalPathOpensHTMLAsText() throws {
    let file = try makeFile("a.html", Data("<p>a</p>\n".utf8))
    XCTAssertEqual(UntrustedLink(localPath: file.path).decision, .allow(.text(canonical(file))))
  }

  /// 不可視文字を含むパスは、実在するファイルの名前でも開かず、表示とコピーでは可視化する。
  func testLocalPathWithUnsafeCharactersIsBlockedAndVisualized() throws {
    let file = try makeFile("a\u{202E}b.txt")
    let link = UntrustedLink(localPath: file.path)
    XCTAssertEqual(link.decision, .block(.unsafeCharacters))
    XCTAssertTrue(link.displayString(for: link.decision).hasSuffix("a\\u{202E}b.txt"))
    XCTAssertTrue(link.copyString.hasSuffix("a\\u{202E}b.txt"))
  }
}
