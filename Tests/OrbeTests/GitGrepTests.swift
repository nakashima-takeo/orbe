import XCTest

@testable import Orbe

final class GitGrepTests: OrbeTestCase {
  private static let bom = Data([0xEF, 0xBB, 0xBF])

  private func record(_ path: String, _ number: Int, _ text: Data) -> Data {
    Data(path.utf8) + Data([0]) + Data(String(number).utf8) + Data([0]) + text + Data([0x0A])
  }

  private var output: Data {
    record("a.txt", 1, Self.bom + Data("first".utf8))
      + record("we\nird.txt", 2, Data("crlf\r".utf8))
      + record("bad.txt", 3, Data([0x61, 0xFF, 0x62]))
      + record("b.txt", 2, Self.bom + Data("kept".utf8))
  }

  private let expected = [
    GitGrep.Line(path: "a.txt", number: 1, text: "first"),
    GitGrep.Line(path: "we\nird.txt", number: 2, text: "crlf\r"),
    GitGrep.Line(path: "bad.txt", number: 3, text: "a\u{FFFD}b"),
    GitGrep.Line(path: "b.txt", number: 2, text: "\u{FEFF}kept"),
  ]

  func testLinesAreReadFromRecordsWhateverTheChunking() {
    var whole = GitGrep.Parser()
    XCTAssertEqual(whole.feed(output), expected)

    var byteByByte = GitGrep.Parser()
    var lines: [GitGrep.Line] = []
    for byte in output { lines += byteByByte.feed(Data([byte])) }
    XCTAssertEqual(lines, expected, "塊の境で割れた行は持ち越して 1 行に読む")
  }

  private func ended(
    _ ending: GitRunner.Ending, status: Int32 = 0, stderr: String = ""
  ) -> GitRunner.Output {
    GitRunner.Output(
      status: status, stdout: Data(), stderr: Data(stderr.utf8), ending: ending,
      exited: ending != .launchFailed)
  }

  func testTheEndingIsReadAsAQueryError() {
    XCTAssertNil(GitGrep.failure(of: ended(.completed, status: 0)))
    XCTAssertNil(GitGrep.failure(of: ended(.completed, status: 1)))
    XCTAssertNil(GitGrep.failure(of: ended(.cancelled, status: 15)), "止めた検索は断られたのではない")
    XCTAssertEqual(
      GitGrep.failure(of: ended(.launchFailed, status: -1, stderr: "no such directory\n")),
      .couldNotStart)
    XCTAssertEqual(
      GitGrep.failure(of: ended(.completed, status: 128, stderr: "fatal: bad pattern\nusage\n")),
      .refused("fatal: bad pattern"))
    XCTAssertEqual(GitGrep.failure(of: ended(.completed, status: 2)), .refused("git grep 2"))
  }
}
