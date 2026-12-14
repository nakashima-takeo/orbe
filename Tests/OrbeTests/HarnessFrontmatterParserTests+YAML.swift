import Foundation
import XCTest

@testable import Orbe

/// `HarnessFrontmatterParser` の YAML 1.2 型分類・引用エスケープ・禁止文字・ブロックスカラー・
/// 配列・未対応構文拒否を守る。
extension HarnessFrontmatterParserTests {
  /// YAML 1.2 非文字列型を拒否し、YAML 1.1 のみの語や URL・全角コロンは文字列として受理する。
  func testPlainScalarYAML12TypeClassificationAndColonRules() {
    let nonStrings = [
      "null", "Null", "~", "true", "FALSE", "0", "-42", "0o755", "0x1f",
      "3.14", ".5", "1.", "1e+5", ".inf", "-.Inf", ".nan",
    ]
    for token in nonStrings {
      assertSkillError(
        Data("---\nname: s\ndescription: \(token)\n---\n".utf8),
        .typeMismatch(key: "description"))
    }

    for accepted in ["yes", "no", "on", "off", "1_000", "https://example.com/a#frag", "項目：説明"] {
      let outcome = HarnessFrontmatterParser.parseSkill(
        data: Data("---\nname: s\ndescription: \(accepted)\n---\n".utf8), expectedName: "s")
      XCTAssertEqual(outcome.value?.description, accepted, "文字列受理されるべき: \(accepted)")
    }

    assertSkillError(Data("---\nname: s\ndescription: a: b\n---\n".utf8), .invalidSyntax)
    assertSkillError(Data("---\nname: s\ndescription: trail:\n---\n".utf8), .invalidSyntax)
  }

  /// 二重・単一引用エスケープを復号し、未知エスケープ・孤立サロゲート・禁止制御／Bidi／区切り文字を拒否する。
  func testQuotedEscapesAndForbiddenScalarCharacters() {
    let ok = HarnessFrontmatterParser.parseSkill(
      data: Data(
        #"---\#nname: 's'\#ndescription: "a\tb\nc \x41\u3042\U0001F600 \\\""\#n---\#n"#.utf8),
      expectedName: "s")
    XCTAssertEqual(ok.value?.description, "a\tb\nc Aあ😀 \\\"")

    let single = HarnessFrontmatterParser.parseSkill(
      data: Data("---\nname: s\ndescription: 'it''s ok'\n---\n".utf8), expectedName: "s")
    XCTAssertEqual(single.value?.description, "it's ok")

    assertSkillError(Data("---\nname: s\ndescription: \"\\q\"\n---\n".utf8), .invalidEscape)
    assertSkillError(Data("---\nname: s\ndescription: \"\\uD800\"\n---\n".utf8), .invalidEscape)
    assertSkillError(Data("---\nname: s\ndescription: \"unclosed\n---\n".utf8), .invalidSyntax)
    assertSkillError(Data("---\nname: s\ndescription: 'unclosed\n---\n".utf8), .invalidSyntax)
    assertSkillError(Data("---\nname: s\ndescription: \"ok\" junk\n---\n".utf8), .invalidSyntax)

    let forbidden = ["\\0", "\\a", "\\r", "\\N", "\\L", "\\P", "\u{007F}", "\u{202E}"]
    for token in forbidden {
      assertSkillError(
        Data("---\nname: s\ndescription: \"x\(token)y\"\n---\n".utf8), .forbiddenCharacter)
    }
  }

  /// ブロックスカラー `|` / `>` の折りたたみ・明示インデント・chomp・不正ヘッダを守る。
  func testBlockScalarsFoldingChompAndHeaders() {
    let folded = """
      ---
      name: |-
        s
      description: >2-
        line1
        line2

        para2
          indented
      ---
      """
    let outcome = HarnessFrontmatterParser.parseSkill(data: Data(folded.utf8), expectedName: "s")
    XCTAssertEqual(outcome.value?.name, "s", "|- は末尾改行を除去")
    XCTAssertEqual(outcome.value?.description, "line1 line2\npara2\n  indented")

    // `|` (clip) は末尾改行を残すため、トリムしない `name` 欄では不正スキル名になる。
    assertSkillError(
      Data("---\nname: |\n  s\ndescription: d\n---\n".utf8), .invalidSkillName("s\n"))

    let reordered = "---\nname: s\ndescription: |2+\n    keep\n---\n"
    XCTAssertEqual(
      HarnessFrontmatterParser.parseSkill(data: Data(reordered.utf8), expectedName: "s")
        .value?.description,
      "keep")
    assertSkillError(Data("---\nname: s\ndescription: |0\n  x\n---\n".utf8), .invalidSyntax)
    assertSkillError(Data("---\nname: s\ndescription: |\n\tx\n---\n".utf8), .tabIndentation)
    assertSkillError(
      Data("---\nname: s\ndescription: |\n    \n  x\n---\n".utf8), .invalidIndentation)
  }

  /// フロー配列・ブロック配列（0 インデント含む）と未対応 YAML 構文の拒否を守る。
  func testSequencesAndDisallowedYAMLConstructs() {
    let validBlock = "---\ndescription: d\nallowed-skills:\n- a\n- 'b'\nallowed-roles: []\n---\n"
    let role = HarnessFrontmatterParser.parseRole(data: Data(validBlock.utf8), expectedName: "r")
    XCTAssertEqual(role.value?.allowedSkills, ["a", "b"])
    XCTAssertEqual(role.value?.allowedRoles, [])

    assertRoleError(
      Data("---\ndescription: d\nallowed-skills:\n---\n".utf8), .typeMismatch(key: "allowed-skills")
    )
    assertRoleError(Data("---\ndescription: d\nallowed-skills: [a,]\n---\n".utf8), .invalidSyntax)
    assertRoleError(
      Data("---\ndescription: d\nallowed-skills: [a, , b]\n---\n".utf8), .invalidSyntax)
    assertRoleError(
      Data("---\ndescription: d\nallowed-skills: [1]\n---\n".utf8),
      .typeMismatch(key: "allowed-skills"))
    assertRoleError(
      Data("---\ndescription: d\nallowed-skills: [[a]]\n---\n".utf8), .unsupportedSyntax)
    assertRoleError(
      Data("---\ndescription: d\nallowed-skills:\n  - a\n    - b\n---\n".utf8), .invalidIndentation)
    assertRoleError(
      Data("---\ndescription: d\nallowed-skills:\n  -\n---\n".utf8),
      .typeMismatch(key: "allowed-skills"))
    assertRoleError(
      Data("---\ndescription: d\nallowed-skills:\n  - - a\n---\n".utf8), .unsupportedSyntax)

    assertSkillError(
      Data("---\n%YAML 1.2\nname: s\ndescription: d\n---\n".utf8), .unsupportedSyntax)
    assertSkillError(
      Data("---\nname: s\ndescription: d\n...\n---\n".utf8), .unsupportedSyntax)
    assertSkillError(Data("---\nname: s\ndescription: &a x\n---\n".utf8), .unsupportedSyntax)
    assertSkillError(Data("---\nname: s\ndescription: *a\n---\n".utf8), .unsupportedSyntax)
    assertSkillError(Data("---\nname: s\ndescription: !str x\n---\n".utf8), .unsupportedSyntax)
    assertSkillError(Data("---\nname: s\ndescription: {}\n---\n".utf8), .unsupportedSyntax)
    assertSkillError(Data("---\n\tname: s\ndescription: d\n---\n".utf8), .tabIndentation)
  }

  /// 平文スカラー末尾・コメント前のタブで YAML 1.2 非文字列型判定をすり抜けない。
  func testPlainScalarTrailingTabDoesNotBypassYAML12TypeCheck() {
    assertSkillError(
      Data("---\nname: s\ndescription: true\t# comment\n---\n".utf8),
      .typeMismatch(key: "description"))
    assertSkillError(
      Data("---\nname: s\ndescription: 123\t\n---\n".utf8),
      .typeMismatch(key: "description"))
    assertSkillError(
      Data("---\nname: s\ndescription: null\t# c\n---\n".utf8),
      .typeMismatch(key: "description"))
    let named = HarnessFrontmatterParser.parseSkill(
      data: Data("---\nname: s\t# comment\ndescription: ok\n---\n".utf8), expectedName: "s")
    XCTAssertEqual(named.value?.name, "s")
  }

  /// 先頭スペース直後の結合文字が `dropFirst` で消失せず、コメント・配列・ブロックスカラーが誤解析されない。
  func testLeadingSpaceBeforeCombiningMarkDoesNotDropAccent() {
    let fakeComment = "---\nname: s\n \u{0301}# not a comment\ndescription: d\n---\n"
    XCTAssertNil(
      HarnessFrontmatterParser.parseSkill(data: Data(fakeComment.utf8), expectedName: "s").value)

    let fakeItem = "---\ndescription: d\nallowed-skills:\n  \u{0301}- foo\n---\n"
    XCTAssertNil(
      HarnessFrontmatterParser.parseRole(data: Data(fakeItem.utf8), expectedName: "r").value)

    let block = "---\nname: s\ndescription: |2\n  \u{0301}abc\n---\n"
    XCTAssertEqual(
      HarnessFrontmatterParser.parseSkill(data: Data(block.utf8), expectedName: "s")
        .value?.description,
      "\u{0301}abc")
  }

  /// フロー配列の先頭・カンマ直後の `#` は空白有無に応じて `.invalidSyntax` 理由を出し分ける。
  func testFlowSequenceLeadingHashAfterSpaceIsCommentSyntaxError() {
    let spaceOpen = HarnessFrontmatterParser.parseRole(
      data: Data("---\ndescription: d\nallowed-skills: [ #foo]\n---\n".utf8), expectedName: "r")
    let tightOpen = HarnessFrontmatterParser.parseRole(
      data: Data("---\ndescription: d\nallowed-skills: [#foo]\n---\n".utf8), expectedName: "r")
    XCTAssertEqual(spaceOpen.diagnostics.first?.code, .invalidSyntax)
    XCTAssertEqual(tightOpen.diagnostics.first?.code, .invalidSyntax)
    XCTAssertNotEqual(
      spaceOpen.diagnostics.first?.message, tightOpen.diagnostics.first?.message,
      "空白後 #（コメント未終端）と直後 #（平文開始不可）を区別する")
    assertRoleError(
      Data("---\ndescription: d\nallowed-skills: [a, #foo]\n---\n".utf8), .invalidSyntax)
    assertRoleError(
      Data("---\ndescription: d\nallowed-skills: [a,#foo]\n---\n".utf8), .invalidSyntax)
  }

  /// YAML 1.2.2 のインデント外分離空白タブとブロックスカラーのスペース後タブを受理し、
  /// 行頭インデントのタブは拒否する。
  func testYAML12HorizontalTabSeparatorsAndBlockIndentAfterSpaces() {
    let roleDoc =
      "---\n\t\n\t# tab comment\ndescription:\t\"ok\"\t# trailing\n"
      + "allowed-skills:\t[\ta\t,\t'b'\t]\t# flow\n"
      + "allowed-roles:\n  -\tc\t# block\n---\n"
    let role = HarnessFrontmatterParser.parseRole(data: Data(roleDoc.utf8), expectedName: "r")
    XCTAssertEqual(role.diagnostics, [])
    XCTAssertEqual(role.value?.description, "ok")
    XCTAssertEqual(role.value?.allowedSkills, ["a", "b"])
    XCTAssertEqual(role.value?.allowedRoles, ["c"])

    assertRoleError(
      Data("---\ndescription: d\nallowed-skills:\n  \t- a\n---\n".utf8), .tabIndentation)
    assertSkillError(
      Data("---\nname: |-\n  \tfirst\n  second\ndescription: d\n---\n".utf8),
      .invalidSkillName("\tfirst\nsecond"))
  }

  /// 全生行の禁止文字検査がコメント内の Bidi・行区切りを行番号付きで拒否し、
  /// 非空・非コメント行の先頭タブでは `.tabIndentation` を優先する。
  func testRawFrontmatterLinesRejectForbiddenCharactersAndKeepTabPriority() {
    let commentBidi = HarnessFrontmatterParser.parseSkill(
      data: Data("---\n# bad \u{202E}\nname: s\ndescription: d\n---\n".utf8), expectedName: "s")
    XCTAssertNil(commentBidi.value)
    XCTAssertEqual(commentBidi.diagnostics.first?.code, .forbiddenCharacter)
    XCTAssertEqual(commentBidi.diagnostics.first?.line, 2)

    let inlineSep = HarnessFrontmatterParser.parseSkill(
      data: Data("---\nname: s\ndescription: d # \u{2028}\n---\n".utf8), expectedName: "s")
    XCTAssertNil(inlineSep.value)
    XCTAssertEqual(inlineSep.diagnostics.first?.code, .forbiddenCharacter)
    XCTAssertEqual(inlineSep.diagnostics.first?.line, 3)

    let tabCommentBidi = HarnessFrontmatterParser.parseSkill(
      data: Data("---\n\t# \u{202E}\nname: s\ndescription: d\n---\n".utf8), expectedName: "s")
    XCTAssertNil(tabCommentBidi.value)
    XCTAssertEqual(tabCommentBidi.diagnostics.first?.code, .forbiddenCharacter)
    XCTAssertEqual(tabCommentBidi.diagnostics.first?.line, 2)

    let tabCodeBidi = HarnessFrontmatterParser.parseSkill(
      data: Data("---\n\tname: s # \u{202E}\ndescription: d\n---\n".utf8), expectedName: "s")
    XCTAssertNil(tabCodeBidi.value)
    XCTAssertEqual(tabCodeBidi.diagnostics.first?.code, .tabIndentation)
    XCTAssertEqual(tabCodeBidi.diagnostics.first?.line, 2)
  }

  /// スカラー単位の字句解析により、結合文字が `#`・引用符・未対応記号と融合して誤解析されない。
  func testScalarSliceAvoidsGraphemeFusionInCommentsQuotesAndDisallowedStarts() {
    let comment = HarnessFrontmatterParser.parseSkill(
      data: Data("---\nname: s\ndescription: ok #\u{0301} c\n---\n".utf8), expectedName: "s")
    XCTAssertEqual(comment.value?.description, "ok")

    let single = HarnessFrontmatterParser.parseSkill(
      data: Data("---\nname: s\ndescription: 'a''\u{0301}b'\n---\n".utf8), expectedName: "s")
    XCTAssertEqual(single.value?.description, "a'\u{0301}b")

    let double = HarnessFrontmatterParser.parseSkill(
      data: Data("---\nname: s\ndescription: \"\u{0301}\"\n---\n".utf8), expectedName: "s")
    XCTAssertEqual(double.value?.description, "\u{0301}")

    assertSkillError(
      Data("---\nname: s\ndescription: &\u{0301}x\n---\n".utf8), .unsupportedSyntax)
  }
}
