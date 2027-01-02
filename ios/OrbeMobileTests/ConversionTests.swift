import Foundation
import OrbeRemoteClient
import OrbeRemoteWire
import Testing

@testable import OrbeMobile

struct ConversionTests {
  typealias Wire = RemoteRequestContent

  let interrupt = Wire.Choice(optionId: "interrupt", label: "中断", kind: "interrupt")

  struct TabRow {
    let tab: RemoteState.Tab
    let state: Mac.AgentState?
    var isShell = false
  }

  @Test(
    "タブの状態は、知らない値と、エージェントのいないタブでは持たない",
    arguments: [
      TabRow(tab: .row("waiting"), state: .waiting),
      TabRow(tab: .row("done", message: "完了"), state: .done(message: "完了")),
      TabRow(tab: .row("working"), state: .working),
      TabRow(tab: .row("idle"), state: .idle),
      TabRow(tab: .row("sleeping"), state: nil),
      TabRow(tab: .row(nil), state: nil, isShell: true),
      TabRow(tab: .row(nil, isDormant: true), state: nil),
      TabRow(tab: .row(nil, agent: nil, isDormant: true), state: nil, isShell: true),
      TabRow(tab: .row(nil, kind: "harness", agent: nil), state: nil),
    ])
  func tabState(row: TabRow) {
    let tab = Mac.Tab(row.tab)
    #expect(tab.activity?.state == row.state)
    #expect(tab.isShell == row.isShell)
  }

  @Test("エージェントの名前は、状態の無いハーネスのタブにも出し、シェルに戻った端末のタブには出さない") func agentName() {
    #expect(Mac.Tab(.row(nil, kind: "harness")).agent == "claude")
    #expect(Mac.Tab(.row(nil)).agent == nil)
    #expect(Mac.Tab(.row("idle")).agent == "claude")
  }

  @Test("問い合わせの持ち主は、ジョブ・バックグラウンドの作業・タブを区別し、知らない種類には答えさせない") func requestOwner() {
    let workspace = UUID()
    let job = RemoteRequest.Job(
      workspaceId: workspace, jobId: "nightly", name: "夜の点検", runId: UUID())
    #expect(
      Mac.Request(.permission("a", tab: nil, job: job))?.owner
        == .job(workspaceID: workspace, name: "夜の点検"))
    #expect(
      Mac.Request(.permission("a", background: .init(cwd: "/tmp")))?.owner
        == .background(tab: 1, folder: "/tmp"))
    #expect(Mac.Request(.permission("a"))?.owner == .tab(1))
    #expect(Mac.Request(.permission("a", heading: nil))?.heading == "許可")
    #expect(Mac.Request(.permission("a", kind: "vote"))?.isAnswerable == false)
    #expect(Mac.Request(.permission("a", kind: "plan"))?.isAnswerable == true)
  }

  @Test("並びは Mac の順に従い、Mac の利用者のフォルダーは ~ で示す") func ordersRows() {
    let ids = [UUID(), UUID(), UUID()]
    let paths = ["/Users/me", "/Users/Shared/orbe", "/Users/me/dev/Users/me"]
    let contents = Mac.Contents(
      RemoteState(
        workspaces: zip(ids, paths).enumerated().map {
          RemoteState.Workspace(id: $1.0, name: "", rootPath: $1.1, order: 2 - $0)
        }, tabs: [.row(nil, id: 3), .row(nil, id: 1)], requests: []))
    #expect(contents.workspaces.map(\.id) == ids.reversed())
    #expect(contents.workspaces.map(\.path) == ["~/dev/Users/me", "/Users/Shared/orbe", "~"])
    #expect(contents.tabs.map(\.id) == [1, 3])
  }

  @Test(
    "途中の会話の知らない状態は、始まったことを確かめられていないものとして扱う",
    arguments: [
      ("starting", .starting), ("not_started", .notStarted), ("failed", .failed),
      ("unknown", .unknown), ("queued", .notStarted),
    ] as [(String, Mac.Start.State)])
  func startState(state: String, converted: Mac.Start.State) {
    let id = UUID()
    var tab = RemoteState.Tab.row(nil)
    tab.startId = id
    let contents = Mac.Contents(
      RemoteState(workspaces: [.sample], tabs: [tab], requests: [], starts: [.row(id, state)]))
    #expect(
      contents.starts == [
        Mac.Start(
          id: id, workspaceID: RemoteState.Workspace.sample.id, agent: "claude", state: converted,
          number: 7, name: "指示が失われる", excerpt: "直して", message: "理由")
      ])
    #expect(contents.tabs.map(\.startID) == [id])
  }

  @Test("許可の材料は、知らない種類でも文があれば文として出し、無ければ省略した数に足す") func permissionMaterials() {
    let rows = [
      Wire.Row(kind: "context", text: "a"), Wire.Row(kind: "removed", text: "b"),
      Wire.Row(kind: "added", text: "c"), Wire.Row(skippedLines: 4),
    ]
    let content = RequestContent(
      Wire(
        requestId: "a", cwd: "/tmp", permissionTitle: "Bash",
        materials: [
          Wire.Material(kind: "command", text: "ls", truncated: true),
          Wire.Material(diffOf: "a.txt", added: 1, removed: 1, rows: rows, truncated: false),
          Wire.Material(diffOf: "b.txt", added: nil, removed: nil, rows: nil, truncated: true),
          Wire.Material(kind: "arguments", text: "{}", truncated: false),
          Wire.Material(kind: "notes", text: "補足", truncated: false),
        ], omittedMaterials: 2, choices: [interrupt]))
    let changes = Diff.Changes(
      added: 1, removed: 1, rows: [.context("a"), .removed("b"), .added("c"), .skipped(4)])
    #expect(
      content
        == .permission(
          Permission(
            title: "Bash", folder: "/tmp",
            materials: [
              .command(Excerpt(text: "ls", isTruncated: true)),
              .diff(Diff(path: "a.txt", changes: changes)),
              .diff(Diff(path: "b.txt", isTruncated: true)), .arguments(Excerpt(text: "{}")),
              .text(Excerpt(text: "補足")),
            ], omittedMaterials: 2,
            choices: [Choice(id: "interrupt", label: "中断", kind: .interrupt)])))
  }

  @Test("文の無い知らない材料は、黙って捨てずに省略した数に足す") func unknownMaterialWithoutText() throws {
    let json = """
      {"requestId":"a","kind":"permission","title":"Bash","omittedMaterials":1,
       "materials":[{"kind":"image","truncated":false}],
       "choices":[{"optionId":"x","label":"保留","kind":"later"}]}
      """
    let content = try JSONDecoder().decode(Wire.self, from: Data(json.utf8))
    #expect(
      RequestContent(content)
        == .permission(
          Permission(
            title: "Bash", materials: [], omittedMaterials: 2,
            choices: [Choice(id: "x", label: "保留", kind: .other)])))
  }

  @Test("計画は、本文と作業フォルダーを出し、選択肢の説明と文章の要否を残す") func plan() {
    let choices = [
      Wire.Choice(optionId: "auto", label: "承認", kind: "allow_always", description: "確認なしで編集します。"),
      Wire.Choice(optionId: "revise", label: "修正を依頼", kind: "reject", requiresText: true),
    ]
    let content = RequestContent(
      Wire(
        requestId: "a", cwd: "/tmp", planTitle: "計画",
        materials: [Wire.Material(kind: "text", text: "# 計画", truncated: true)],
        omittedMaterials: 0, choices: choices))
    #expect(
      content
        == .plan(
          Plan(
            folder: "/tmp", body: Excerpt(text: "# 計画", isTruncated: true),
            choices: [
              Choice(id: "auto", label: "承認", kind: .allowAlways, description: "確認なしで編集します。"),
              Choice(id: "revise", label: "修正を依頼", kind: .reject, requiresText: true),
            ])))
  }

  struct PlanMaterials {
    let materials: [Wire.Material]
    var omitted = 0
    let isTruncated: Bool
  }

  @Test(
    "計画を省略したと示すのは、本文が切れたときと、本文のほかに出していない材料があるときだけ",
    arguments: [
      PlanMaterials(
        materials: [.init(kind: "text", text: "# 計画", truncated: false)], isTruncated: false),
      PlanMaterials(
        materials: [.init(kind: "text", text: "# 計画", truncated: true)], isTruncated: true),
      PlanMaterials(
        materials: [.init(kind: "text", text: "# 計画", truncated: false)], omitted: 1,
        isTruncated: true),
      PlanMaterials(
        materials: [
          .init(kind: "text", text: "# 計画", truncated: false),
          .init(kind: "command", text: "ls", truncated: false),
        ], isTruncated: true),
      PlanMaterials(materials: [], isTruncated: true),
    ])
  func planOmission(plan: PlanMaterials) {
    let arguments = Wire.Material(
      kind: "arguments", text: "{\"plan\":\"# 計画\"}", truncated: true)
    let content = RequestContent(
      Wire(
        requestId: "a", cwd: "/tmp", planTitle: "# 計画", materials: plan.materials + [arguments],
        omittedMaterials: plan.omitted, choices: []))
    #expect(
      content
        == .plan(
          Plan(
            folder: "/tmp", body: Excerpt(text: "# 計画", isTruncated: plan.isTruncated),
            choices: [])))
  }

  @Test("質問は、作業フォルダーを残し、見出しが無ければ番号を付け、答えは質問の順に、選択肢と文で渡す") func questions() {
    let options = [Wire.Option(optionId: "0", label: "A", description: nil)]
    let questions = ["方式", nil].enumerated().map { index, header in
      Wire.Question(
        questionId: String(index), header: header, question: "どちらですか", multiSelect: index == 1,
        freeText: true, options: options)
    }
    let content = RequestContent(
      Wire(requestId: "a", cwd: "/tmp", questions: questions, choices: []))
    guard case .questions(let shown) = content else {
      Issue.record("質問になりません")
      return
    }
    #expect(shown.folder == "/tmp")
    #expect(shown.items.map(\.header) == ["方式", "質問 2"])
    #expect(shown.items.map(\.allowsMultiple) == [false, true])
    let answer = Answer.questions([
      QuestionAnswer(question: "0", options: ["0"]),
      QuestionAnswer(question: "1", options: ["0"], text: "両方"),
    ])
    #expect(
      answer.remote(to: "a")
        == RemoteRequestAnswer(
          requestId: "a",
          answers: [
            .init(questionId: "0", optionIds: ["0"]),
            .init(questionId: "1", optionIds: ["0"], text: "両方"),
          ]))
  }

  @Test("登録の情報が Mac と一致しない失敗は、つながらない失敗と分けて示す") func registrationFailures() {
    #expect(Registration.Failure(.infoMismatch) == .infoMismatch)
    #expect(Registration.Failure(.endpointNotChanged) == .endpointNotChanged)
    #expect(Registration.Failure(.unreachable(.noResponse)) == .unreachable(.unresponsive))
  }

  @Test("登録の情報と番号は、文字にしても中身を出さない") func hidesRegistration() {
    let texts = ["412903", "000000"].map { secret in
      let values: [Any] = [
        Registration(macID: UUID(), macName: "Mac", code: secret),
        Registration.Confirmation(number: secret),
      ]
      return values.map { value in
        var dumped = ""
        dump(value, to: &dumped)
        return "\(value) \(String(reflecting: value)) \(dumped)"
      }
    }
    #expect(texts[0] == texts[1])
  }

  @Test("一度も送れていないときだけ、届いていないと言える失敗にする") func requestFailures() {
    #expect(
      Failure(RequestFailure.unreachable(.noTailnet, wasSent: false)) == .unreachable(.tailscaleOff)
    )
    #expect(Failure(RequestFailure.unreachable(.noResponse, wasSent: true)) == .noResponse)
    #expect(Failure(RequestFailure.unreadableReply) == .unconfirmed)
    #expect(Failure(RequestFailure.unavailable(message: "busy")) == .unavailable)
    #expect(Failure(RequestFailure.refused(code: -32602, message: "invalid")) == .invalid)
  }

  @Test(
    "届かなかった答えは理由を分け、Mac も分からないときは、届かなかったと言わない",
    arguments: [
      (.closed, .undelivered(.closed)), (.agentEnded, .undelivered(.agentEnded)),
      (.macOnly, .undelivered(.macOnly)), (.notFound, .unconfirmed),
    ] as [(RemoteAnswerOutcome.UndeliveredReason, Failure)])
  func undeliveredAnswer(reason: RemoteAnswerOutcome.UndeliveredReason, failure: Failure) {
    #expect(throws: failure) { try Receipt(.notDelivered(reason)) }
  }
}
