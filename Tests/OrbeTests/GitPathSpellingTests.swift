import XCTest

@testable import Orbe

final class GitPathSpellingTests: OrbeTestCase {
  private func gitPath(_ path: String, in paths: [String], ignoresCase: Bool = true) -> String? {
    let spelling = GitPathSpelling(ignoresCase: ignoresCase)
    let table = Dictionary(uniqueKeysWithValues: paths.map { ($0, ()) })
    return spelling.gitPath(of: path, in: table, folded: spelling.folded(paths))
  }

  func testAPathIsFoundRegardlessOfCaseOnlyWhereGitIgnoresIt() {
    XCTAssertEqual(gitPath("SRC/Main.txt", in: ["src/main.txt"]), "src/main.txt")
    XCTAssertNil(gitPath("SRC/Main.txt", in: ["src/main.txt"], ignoresCase: false))
  }

  func testTheSameSpellingWins() {
    let paths = ["README", "readme"]
    XCTAssertEqual(paths.map { gitPath($0, in: paths) }, paths)
  }

  func testOnlyASCIILettersIgnoreCase() {
    let decomposed = "E\u{301}/A.txt"
    XCTAssertEqual(gitPath(decomposed, in: ["\u{c9}/a.txt"]), "\u{c9}/a.txt")
    XCTAssertNil(gitPath(decomposed, in: ["\u{e9}/a.txt"]))
  }
}
