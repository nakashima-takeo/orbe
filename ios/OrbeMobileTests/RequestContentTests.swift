import Testing

@testable import OrbeMobile

struct RequestContentTests {
  func permission(
    _ materials: [Material], title: String = "Bash", omitting omitted: Int = 0
  ) -> Permission {
    Permission(
      title: title, materials: materials, omittedMaterials: omitted,
      choices: SampleTexts.permissionChoices)
  }

  @Test(
    "許可の題名は、材料から読み取れなければ出す",
    arguments: [
      ("Fetch https://example.com", [.text(Excerpt(text: "変更点を要約する"))]),
      ("Bash", [.arguments(Excerpt(text: "{}"))]),
      ("Edit", [.diff(Diff(path: "README.md"))]),
      ("example.com への接続", []),
    ] as [(String, [Material])])
  func showsTitle(title: String, materials: [Material]) {
    #expect(permission(materials, title: title).visibleTitle == title)
  }

  @Test(
    "許可の題名は、コマンドか文の先頭、または差分のパスと同じなら省く",
    arguments: [
      ("git add . …", .command(Excerpt(text: "git add .\ngit commit"))),
      ("計画の 確認", .text(Excerpt(text: "計画の\n確認\n1. 調査"))),
      ("README.md", .diff(Diff(path: "README.md"))),
    ] as [(String, Material)])
  func omitsRepeatedTitle(title: String, material: Material) {
    #expect(permission([material], title: title).visibleTitle == nil)
  }

  @Test(
    "コマンドの空行は、3 行以上続くときだけ、行数で示す",
    arguments: [
      ("ls\n\n\nrm -rf ~", "ls\n\n\nrm -rf ~"),
      ("ls\n\n\n\nrm -rf ~", "ls\n⋯ 空行 3 行\nrm -rf ~"),
      ("ls\n \n\t\n　\n\nrm -rf ~", "ls\n⋯ 空行 4 行\nrm -rf ~"),
      ("ls\r\n\r\n\r\n\r\nrm -rf ~", "ls\n⋯ 空行 3 行\nrm -rf ~"),
    ])
  func marksBlankLines(command: String, shown: String) {
    #expect(command.markingBlankLines == shown)
  }

  @Test(
    "許可の引数は、ほかの材料が無いときだけ、最初から開く",
    arguments: [
      ([], true),
      ([.command(Excerpt(text: "ls"))], false),
      ([.text(Excerpt(text: "README を読む"))], false),
      ([.diff(Diff(path: "README.md"))], false),
    ] as [([Material], Bool)])
  func opensArgumentsWithoutOtherMaterials(others: [Material], isOpen: Bool) {
    let arguments = Material.arguments(Excerpt(text: "{}"))
    #expect(permission([arguments] + others).isDescribedOnlyByTitle == isOpen)
  }

  @Test(
    "許可の材料が 1 つでも途中で切れているか、載せなかった材料があれば、省略を示す",
    arguments: [
      .command(Excerpt(text: "rm -rf", isTruncated: true)),
      .text(Excerpt(text: "README を", isTruncated: true)),
      .arguments(Excerpt(text: "{", isTruncated: true)),
      .diff(Diff(path: "README.md", isTruncated: true)),
    ] as [Material])
  func showsOmission(truncated: Material) {
    let whole = Material.command(Excerpt(text: "ls"))
    #expect(!permission([whole]).isIncomplete)
    #expect(permission([whole, truncated]).isIncomplete)
    #expect(permission([whole], omitting: 1).isIncomplete)
  }

  @Test("主のボタンは、許可では今回だけ許可する答え、計画では最初の答え") func emphasizesOneChoice() {
    let choices = [
      Choice(id: "always", label: "常に許可", kind: .allowAlways),
      Choice(id: "once", label: "今回のみ許可", kind: .allowOnce),
      Choice(id: "reject", label: "拒否", kind: .reject),
      Choice(id: "interrupt", label: "中断", kind: .interrupt),
    ]
    let permission = RequestContent.permission(
      Permission(title: "", materials: [], choices: choices))
    #expect(choices.map(permission.style) == [.secondary, .primary, .destructive, .plain])
    let plan = RequestContent.plan(SampleTexts.reconnectPlan)
    #expect(SampleTexts.planChoices.map(plan.style) == [.primary, .secondary, .secondary])
  }

  @Test("自由入力は、空のままでは進めず、ほかの問いへ移っても残る") func freeTextIsRequiredAndKept() {
    var draft = QuestionDraft(SampleTexts.cleanupQuestions)
    draft.pick(.freeText)
    draft.freeText = "  "
    #expect(!draft.canAdvance)
    draft.move(to: 1)
    #expect(draft.next == 0)
    draft.move(to: 0)
    draft.freeText = "来週消す"
    #expect(draft.canAdvance)
    draft.move(to: 1)
    #expect(draft.isAnswered(at: 0))
    #expect(draft.canAdvance)
    #expect(draft.next == nil)
    draft.move(to: 0)
    #expect(draft.freeText == "来週消す")
    #expect(draft.isAnswered(at: 1))
  }

  @Test("1 番目の選択肢は、表示した問いでだけ選ばれ、見ていない問いが残る間は送れない") func unseenQuestionIsNotAnswered() {
    let retry = Question(
      id: "2", header: "再試行", body: "失敗したら、もう一度実行しますか？",
      options: [Question.Option(id: "0", label: "実行する", description: "")], allowsFreeText: false)
    var draft = QuestionDraft(SampleTexts.cleanupQuestions + [retry])
    draft.move(to: 2)
    #expect(draft.isPicked(.option("0")))
    #expect(draft.isAnswered(at: 0))
    #expect(!draft.isAnswered(at: 1))
    #expect(draft.answers == nil)
    #expect(draft.next == 1)
    draft.move(to: 1)
    #expect(draft.next == 2)
    draft.move(to: 2)
    #expect(draft.next == nil)
    #expect(draft.answers?.map(\.question) == ["0", "1", "2"])
  }

  @Test("複数選択の質問は、最初の選択肢を選ばずに始まり、付け外しでき、選択肢の順に回答する") func multipleChoice() {
    var draft = QuestionDraft(SampleTexts.checkQuestions)
    #expect(!draft.canAdvance)
    for pick in ["2", "0", "1", "1"] { draft.pick(.option(pick)) }
    draft.pick(.freeText)
    #expect(draft.answers == nil)
    draft.freeText = "表記ゆれ"
    #expect(draft.answers == [QuestionAnswer(question: "0", options: ["0", "2"], text: "表記ゆれ")])
    draft.pick(.freeText)
    #expect(draft.answers == [QuestionAnswer(question: "0", options: ["0", "2"])])
    draft.pick(.option("0"))
    draft.pick(.option("2"))
    #expect(!draft.canAdvance)
  }
}
