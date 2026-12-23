import XCTest

@testable import Orbe

/// ディスクの綴りと git の綴りの突き合わせ。大文字と小文字を区別しないリポジトリで、名前の大文字と小文字だけを変えた
/// ファイルを、git が覚えている前の綴りで引く。
///
/// 壊れると何が起きるか。別のファイルの git の状態と差分が出る。名前の大文字と小文字だけを変えたファイルから、変更の印が消える。
final class GitPathSpellingTests: OrbeTestCase {
  private func gitPath(_ path: String, in paths: [String], ignoresCase: Bool = true) -> String? {
    let spelling = GitPathSpelling(ignoresCase: ignoresCase)
    let table = Dictionary(uniqueKeysWithValues: paths.map { ($0, ()) })
    return spelling.gitPath(of: path, in: table, folded: spelling.folded(paths))
  }

  /// 大文字と小文字だけが違う綴りを引く。区別するリポジトリでは引かない。
  func testAPathIsFoundRegardlessOfCaseOnlyWhereGitIgnoresIt() {
    XCTAssertEqual(gitPath("SRC/Main.txt", in: ["src/main.txt"]), "src/main.txt")
    XCTAssertNil(gitPath("SRC/Main.txt", in: ["src/main.txt"], ignoresCase: false))
  }

  /// 同じ綴りがあれば、大文字と小文字だけが違う綴りより先に採る。
  func testTheSameSpellingWins() {
    let paths = ["README", "readme"]
    XCTAssertEqual(paths.map { gitPath($0, in: paths) }, paths)
  }

  /// 同じとみなすのは、git と同じく ASCII の大文字と小文字だけ。アクセント付きの字は、合成済みでも分解した形でも、大文字と
  /// 小文字を別の字とする。
  func testOnlyASCIILettersIgnoreCase() {
    let decomposed = "E\u{301}/A.txt"
    XCTAssertEqual(gitPath(decomposed, in: ["\u{c9}/a.txt"]), "\u{c9}/a.txt")
    XCTAssertNil(gitPath(decomposed, in: ["\u{e9}/a.txt"]))
  }
}
