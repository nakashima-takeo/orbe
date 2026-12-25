import XCTest

@testable import OrbeEditorCore

extension LineComparisonTests {
  static let containedCases = [
    Case(
      name: "対の行の間に 1 行ずつ残り、字を足しただけなら、残る字が少なくても足した字",
      old: ["let limit = «64»", "return [", "let name = «1»"],
      new: ["let limit = «256»", "return« Compared(hunks:» [", "let name = «2»"]),
    Case(
      name: "行末の語を残して字を消しただけなら、残る字が少なくても消した字",
      old: ["case .list«, .assignmentModelPicker»: break"], new: ["case .list: break"]),
    Case(
      name: "行を消して打ち直す途中の行には付かない", old: ["case .list, .assignmentModelPicker: break"],
      new: ["case .list"]),
    Case(
      name: "字を足しただけの行でも、足した側に 2 行残れば付かない", old: ["return ["],
      new: ["return Compared(hunks: [", "buffer.removeAll()"]),
    Case(
      name: "字を足しただけの行でも、元の側に 2 行残れば付かない", old: ["return [", "buffer.removeAll()"],
      new: ["return Compared(hunks: ["]),
    Case(
      name: "空の行に字を入れた行には付かない", old: ["guard isReady else {", "", "}"],
      new: ["guard isReady else {", "return Compared(hunks: [", "}"]),
  ]
}
