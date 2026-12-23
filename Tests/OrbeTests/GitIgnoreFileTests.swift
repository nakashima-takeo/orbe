import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `.gitignore` への 1 行の追記——足した行は、本物の git で、そのファイルだけに当たる。元の中身は 1 バイトも変わらない。
///
/// 壊れると何が起きるか。`*` を含む名前のファイルを無視させると、ほかのファイルまで git から見えなくなり、コミットから
/// 漏れたことに気づけない。利用者の書いた指定が、行のつながりや文字コードの読み違いで効かなくなる。`.gitignore` がリンクの
/// とき、リンク先にある別のリポジトリのファイルを書き換える。
final class GitIgnoreFileTests: OrbeTestCase {
  private func gitIgnore(_ repo: TempGitRepo) -> URL {
    repo.dir.appendingPathComponent(".gitignore")
  }

  /// git が未追跡として数えるファイル（`.gitignore` を除く）。
  private func untracked(_ repo: TempGitRepo) -> Set<String> {
    let output = repo.git(["status", "--porcelain", "-z", "-uall"])
    XCTAssertTrue(output.isSuccess)
    return Set(output.stdoutText.split(separator: "\0").map { String($0.dropFirst(3)) })
      .subtracting([".gitignore"])
  }

  /// パターンの記号・前後の空白・先頭の `#` と `!` を含む名前でも、当たるのはそのパスの 1 ファイルだけ。
  func testTheAddedLineMatchesOnlyItsFile() throws {
    let names = [
      "*.txt", "a?c", "[ab]", "back\\slash", "#hash", "!bang", " lead", "tail  ", "mid\rdle",
      "日本 語", "dir/*.txt",
    ]
    let others = [
      "b.txt", "abc", "a", "backslash", "hash", "bang", "lead", "tail", "tail ", "dir/b.txt",
      "sub/#hash", "sub/dir/*.txt",
    ]
    let repo = try TempGitRepo()
    for path in names + others { try repo.write(path, "x\n") }
    let all = Set(names + others)
    XCTAssertEqual(untracked(repo), all, "前提: すべて未追跡")

    for name in names {
      try Data().write(to: gitIgnore(repo))
      let line = try XCTUnwrap(GitIgnoreFile.line(for: name), name)
      try GitIgnoreFile.append(line, to: gitIgnore(repo))
      XCTAssertEqual(all.subtracting(untracked(repo)), [name], name)
    }
  }

  /// 1 行で書けない名前——改行を含む名前と、行末の一部として捨てられる CR で終わる名前。
  func testNamesThatDoNotFitInOneLineAreRefused() {
    XCTAssertNil(GitIgnoreFile.line(for: "a\nb"))
    XCTAssertNil(GitIgnoreFile.line(for: "a\r"))
  }

  private struct Appending {
    let name: String
    let existing: Data
    let added: String
  }

  /// 元の中身の後ろに、最後の改行に合わせた 1 行だけが付く。元の指定も足した行も効く。
  func testAppendingKeepsTheExistingBytes() throws {
    let repo = try TempGitRepo()
    for path in ["old.log", "new.txt", "seen.txt"] { try repo.write(path, "x\n") }
    let cases: [Appending] = [
      Appending(name: "LF", existing: Data("old.log\n".utf8), added: "/new.txt\n"),
      Appending(name: "CRLF", existing: Data("old.log\r\n".utf8), added: "/new.txt\r\n"),
      Appending(name: "末尾に改行が無い", existing: Data("old.log".utf8), added: "\n/new.txt\n"),
      Appending(
        name: "CRLF で末尾に改行が無い", existing: Data("# a\r\nold.log".utf8), added: "\r\n/new.txt\r\n"),
      Appending(name: "CR で終わる", existing: Data("# a\r\nold.log\r".utf8), added: "\n/new.txt\r\n"),
      Appending(
        name: "UTF-8 でない", existing: Data([0x23, 0x82, 0xA0, 0x0A]) + Data("old.log\n".utf8),
        added: "/new.txt\n"),
    ]
    for item in cases {
      try item.existing.write(to: gitIgnore(repo))
      try GitIgnoreFile.append("/new.txt", to: gitIgnore(repo))
      XCTAssertEqual(
        try Data(contentsOf: gitIgnore(repo)), item.existing + Data(item.added.utf8), item.name)
      XCTAssertEqual(untracked(repo), ["seen.txt"], item.name)
    }

    try FileManager.default.removeItem(at: gitIgnore(repo))
    try GitIgnoreFile.append("/new.txt", to: gitIgnore(repo))
    XCTAssertEqual(try Data(contentsOf: gitIgnore(repo)), Data("/new.txt\n".utf8), "ファイルが無い")
  }

  /// リンク・git が行として読めない文字コードのファイル・書き込めないファイルには足さず、何も変えない。
  func testFilesThatCannotBeAppendedToAreLeftUntouched() throws {
    let files = FileManager.default
    let file = TestScratch.caseDir.appendingPathComponent("gitignore")
    let link = TestScratch.caseDir.appendingPathComponent("link")
    let original = Data("old.log\n".utf8)
    try original.write(to: file)
    try files.createSymbolicLink(at: link, withDestinationURL: file)
    XCTAssertThrowsError(try GitIgnoreFile.append("/new.txt", to: link))
    XCTAssertEqual(try Data(contentsOf: file), original, "リンク先")
    XCTAssertEqual(try files.destinationOfSymbolicLink(atPath: link.path), file.path)

    try files.setAttributes([.posixPermissions: 0o444], ofItemAtPath: file.path)
    XCTAssertThrowsError(try GitIgnoreFile.append("/new.txt", to: file))
    XCTAssertEqual(try Data(contentsOf: file), original, "読み取り専用")

    let utf16 = TestScratch.caseDir.appendingPathComponent("utf16")
    let encoded = try XCTUnwrap("old.log\n".data(using: .utf16))
    try encoded.write(to: utf16)
    XCTAssertThrowsError(try GitIgnoreFile.append("/new.txt", to: utf16))
    XCTAssertEqual(try Data(contentsOf: utf16), encoded, "UTF-16")
  }
}
