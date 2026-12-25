import OrbeTestSupport
import XCTest

@testable import Orbe

final class CompletionTests: OrbeTestCase {
  private var dir: URL!
  private var zshrc: URL!

  override func setUpWithError() throws {
    dir = TestScratch.caseDir
      .appendingPathComponent("CompletionTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    zshrc = dir.appendingPathComponent(".zshrc")
  }

  private func read() -> String { (try? String(contentsOf: zshrc, encoding: .utf8)) ?? "" }

  func testZshrcURLResolvesUserZdotdirBehindShim() throws {
    let shim = dir.appendingPathComponent("shim")
    try FileManager.default.createDirectory(at: shim, withIntermediateDirectories: true)
    try Data().write(to: shim.appendingPathComponent("orbe-completion.zsh"))
    let user = dir.appendingPathComponent("cfg")
    TestEnvironment.set(["ZDOTDIR": shim.path, "ORBE_USER_ZDOTDIR": user.path])
    XCTAssertEqual(
      CompletionLegacyCleanup.zshrcURL.path, user.appendingPathComponent(".zshrc").path)
  }

  private let legacyBlock = """

    # >>> orbe completion >>>
    [[ -n $LEGACY_GUARD ]] && source "$LEGACY_GUARD"
    # <<< orbe completion <<<

    """

  func testRemoveManagedBlockTakesPrecedingBlankLine() {
    try? Data(("export FOO=1\n" + legacyBlock).utf8).write(to: zshrc)
    CompletionLegacyCleanup.removeManagedBlock(at: zshrc)
    XCTAssertEqual(read(), "export FOO=1\n", "旧 install が入れた前置空行も 1 つ巻き込む")
  }

  func testRemoveManagedBlockNoOpWhenAbsent() {
    let original = "export FOO=1\n"
    try? Data(original.utf8).write(to: zshrc)
    CompletionLegacyCleanup.removeManagedBlock(at: zshrc)
    XCTAssertEqual(read(), original, "block 外は一切触らない")
  }

  func testApplyReplacesCurrentToken() {
    let r = SurfaceView.applyChoice(
      buffer: "git st", replaceStart: 4, replaceEnd: 6, insert: "status", appendSpace: true)
    XCTAssertEqual(r.buffer, "git status ")
    XCTAssertEqual(r.cursor, 11)
  }

  func testApplyUsesScalarOffsetsWithCombiningMarks() {
    let r = SurfaceView.applyChoice(
      buffer: "cafe\u{0301} x", replaceStart: 6, replaceEnd: 7, insert: "yy", appendSpace: false)
    XCTAssertEqual(r.buffer, "cafe\u{0301} yy")
    XCTAssertEqual(r.cursor, 8)
  }

  func testApplyKeepsSuffixAfterCursor() {
    let r = SurfaceView.applyChoice(
      buffer: "git co -m x", replaceStart: 4, replaceEnd: 6, insert: "commit", appendSpace: true)
    XCTAssertEqual(r.buffer, "git commit -m x")
    XCTAssertEqual(r.cursor, 10)
  }

  private func choice(
    _ value: String,
    insertValue: String? = nil,
    commitValue: String? = nil,
    appendSpace: Bool = true,
    type: String? = nil
  ) -> CompletionChoice {
    CompletionChoice(
      value: value, description: "", insertValue: insertValue, commitValue: commitValue,
      appendSpace: appendSpace, type: type)
  }

  func testChoiceTextUsesCommitValueOnEnterAndInsertValueOnTab() {
    let folder = choice(
      "src", insertValue: "src/", commitValue: "src", appendSpace: false, type: "folder")
    XCTAssertEqual(folder.text(advance: false), "src")
    XCTAssertEqual(folder.text(advance: true), "src/")
  }

  func testChoiceTextFallsBackToInsertValueAndValue() {
    XCTAssertEqual(
      choice("main.swift", insertValue: "sub/main.swift").text(advance: false), "sub/main.swift")
    XCTAssertEqual(choice("status").text(advance: true), "status")
  }

  func testRedundantSoleChoiceExactMatch() {
    XCTAssertTrue(SurfaceView.isRedundantSoleChoice([choice("pull")], tokenText: "pull"))
  }

  func testRedundantSoleChoiceMultipleStaysOpen() {
    XCTAssertFalse(
      SurfaceView.isRedundantSoleChoice([choice("pull"), choice("push")], tokenText: "pull"))
  }

  func testRedundantSoleChoiceFolderUsesCommitValue() {
    XCTAssertTrue(
      SurfaceView.isRedundantSoleChoice(
        [
          choice("src", insertValue: "src/", commitValue: "src", appendSpace: false, type: "folder")
        ],
        tokenText: "src"))
  }

  func testRedundantSoleChoicePathPrefixComparesFullInsertValue() {
    let sole = [choice("main.swift", insertValue: "sub/main.swift", type: "file")]
    XCTAssertTrue(
      SurfaceView.isRedundantSoleChoice(sole, tokenText: "sub/main.swift"),
      "トークン全域と完全形が一致するので冗長")
    XCTAssertFalse(
      SurfaceView.isRedundantSoleChoice(sole, tokenText: "main.swift"),
      "basename だけでは完全形と一致しない＝冗長ではない")
  }

  func testRedundantSoleChoiceIsCaseSensitive() {
    XCTAssertFalse(SurfaceView.isRedundantSoleChoice([choice("pull")], tokenText: "PULL"))
  }

  func testRedundantSoleChoiceStaysOpenForUnclosedQuotedFolder() {
    let sole = [
      choice(
        "work space", insertValue: "'work space/", commitValue: "'work space'",
        appendSpace: false, type: "folder")
    ]
    XCTAssertFalse(SurfaceView.isRedundantSoleChoice(sole, tokenText: "'work space"))
  }

  func testRedundantSoleChoiceMatchesEscapedLiteralTilde() {
    let sole = [choice("~", insertValue: "\\~", appendSpace: false, type: "file")]
    XCTAssertTrue(SurfaceView.isRedundantSoleChoice(sole, tokenText: "\\~"))
    XCTAssertFalse(SurfaceView.isRedundantSoleChoice(sole, tokenText: "~"))
  }
}
