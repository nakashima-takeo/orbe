import OrbeTestSupport
import XCTest

@testable import Orbe

/// 端末の入力の行へ入れる参照（`パス:行 `）のパスの起点。壊れると、端末の中のプログラムが違うファイルを読むか、ファイルが
/// 見つからない。
final class FileReferenceTests: OrbeTestCase {
  private var dir: URL { TestScratch.caseDir }

  /// 端末の作業フォルダと同じ worktree の中のファイルは、作業フォルダからの相対パス（上の階層は `..`）、外は絶対パス。
  func testThePathStartsFromTheTerminalsFolderWithinItsWorktree() throws {
    for folder in ["repo/.git", "repo/Sources", "repo/docs/spec"] {
      try FileManager.default.createDirectory(
        at: dir.appendingPathComponent(folder), withIntermediateDirectories: true)
    }
    try FileManager.default.createSymbolicLink(
      at: dir.appendingPathComponent("link"), withDestinationURL: dir.appendingPathComponent("repo")
    )
    let inside = dir.appendingPathComponent("repo/Sources/a.swift")
    let outside = dir.appendingPathComponent("b.swift")
    func input(_ file: URL, _ lines: ClosedRange<Int>, from cwd: String) -> String {
      FileReference(url: file, lines: lines)
        .terminalInput(from: dir.appendingPathComponent(cwd).path)
    }

    XCTAssertEqual(input(inside, 83...83, from: "repo"), "Sources/a.swift:83 ")
    XCTAssertEqual(input(inside, 83...86, from: "repo/docs/spec"), "../../Sources/a.swift:83-86 ")
    XCTAssertEqual(
      input(inside, 1...1, from: "link/docs"), "../Sources/a.swift:1 ", "リンク越しの作業フォルダ")
    XCTAssertEqual(input(outside, 1...1, from: "repo"), outside.path + ":1 ", "worktree の外")
  }

  /// 相対パスの先頭が、シェルやコマンドに特別な意味を持つ字でも、ファイルを指す引数のまま渡る。
  func testAHeadWithASpecialMeaningStaysAPath() throws {
    let files = ["-n.txt", "+a.txt", "~/a.txt", "=ls"]
    let line = files.map {
      FileReference(url: dir.appendingPathComponent($0), lines: 1...1).terminalInput(from: dir.path)
    }.joined()
    for shell in InteractiveShell.allCases {
      XCTAssertEqual(
        try shell.arguments(typed: line, home: dir),
        ["./-n.txt:1", "./+a.txt:1", "./~/a.txt:1", "./=ls:1"], "\(shell)")
    }
  }
}
