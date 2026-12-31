import Foundation

struct SampleData {
  enum Extra: Equatable {
    case plan, macOnlyRequest(screen: String), macOnlyWithoutScreen, secondRequest, otherPermissions
  }

  private(set) var macs: [Mac] = []
  private(set) var tabContents: [TabRef: TabContent] = [:]
  private(set) var requestContents: [RequestRef: RequestContent] = [:]
  private let now: Date

  init(now: Date, including extra: Extra? = nil, isMacMiniOffline: Bool = false) {
    self.now = now
    var pro = Mac.Contents(workspaces: [
      Self.core, Self.gateway, Self.home, Self.ghostty, Self.docs, Self.notes,
    ])
    addCore(to: &pro, including: extra)
    addGateway(to: &pro)
    addGhostty(to: &pro, including: extra)
    addDocs(to: &pro, including: extra)
    var mini = Mac.Contents(workspaces: [Self.core, Self.remote, Self.docs, Self.home])
    addMini(to: &mini, including: extra)
    macs = [
      Mac(id: Self.macBookPro, name: "MacBook Pro", link: .connected(pro)),
      Mac(
        id: Self.macMini, name: "Mac mini",
        link: isMacMiniOffline ? .disconnected(lastConnected: today(14, 38)) : .connected(mini)),
    ]
  }
}

extension SampleData {
  static let macBookPro = UUID()
  static let macMini = UUID()
  static let macStudio = UUID()

  static let core = workspace("orbe-core", "~/dev/orbe")
  static let gateway = workspace("api-gateway", "~/work/api-gw")
  static let home = workspace("Home", "~/orbe")
  static let ghostty = workspace("ghostty-fork", "~/dev/ghostty")
  static let docs = workspace("api-docs", "~/work/api-docs")
  static let notes = workspace("notes", "~/notes")
  static let remote = workspace("orbe-remote-ios", "~/dev/orbe-ios")

  static let emitTab = TabRef(mac: macBookPro, id: 1)
  static let docsTab = TabRef(mac: macBookPro, id: 2)
  static let serverTab = TabRef(mac: macBookPro, id: 3)
  static let gatewayTab = TabRef(mac: macBookPro, id: 4)
  static let rateTab = TabRef(mac: macBookPro, id: 5)
  static let cellTab = TabRef(mac: macBookPro, id: 6)
  static let rendererTab = TabRef(mac: macBookPro, id: 7)
  static let zigTab = TabRef(mac: macBookPro, id: 8)
  static let wordsTab = TabRef(mac: macBookPro, id: 9)
  static let tocTab = TabRef(mac: macBookPro, id: 10)
  static let buildTab = TabRef(mac: macBookPro, id: 11)
  static let releaseTab = TabRef(mac: macMini, id: 1)
  static let nightTab = TabRef(mac: macMini, id: 2)
  static let reconnectTab = TabRef(mac: macMini, id: 3)
  static let ciTab = TabRef(mac: macMini, id: 4)

  static let emitRequest = RequestRef(mac: macBookPro, id: "emit")
  static let adapterRequest = RequestRef(mac: macBookPro, id: "adapter")
  static let gatewayRequest = RequestRef(mac: macBookPro, id: "gateway")
  static let jobRequest = RequestRef(mac: macMini, id: "job")
  static let issueRequest = RequestRef(mac: macMini, id: "issue")
  static let formatRequest = RequestRef(mac: macMini, id: "format")

  private static func workspace(_ name: String, _ path: String) -> Mac.Workspace {
    Mac.Workspace(id: UUID(), name: name, path: path)
  }
}

extension SampleData {
  private func minutesAgo(_ minutes: Double) -> Date { now.addingTimeInterval(-60 * minutes) }

  private func daysAgo(_ days: Int) -> Date {
    Calendar.current.date(byAdding: .day, value: -days, to: now) ?? now
  }

  private func today(_ hour: Int, _ minute: Int) -> Date {
    Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: now) ?? now
  }

  private mutating func add(
    _ ref: TabRef, to contents: inout Mac.Contents, in workspace: Mac.Workspace, _ title: String,
    _ activity: Mac.Activity? = nil, showing content: TabContent
  ) {
    contents.tabs.append(
      Mac.Tab(id: ref.id, workspaceID: workspace.id, title: title, activity: activity))
    tabContents[ref] = content
  }

  private mutating func add(
    _ request: Mac.Request, on mac: Mac.ID, to contents: inout Mac.Contents,
    showing content: RequestContent
  ) {
    contents.requests.append(request)
    requestContents[RequestRef(mac: mac, id: request.id)] = content
  }

  private mutating func addCore(to contents: inout Mac.Contents, including extra: Extra?) {
    add(
      Self.emitTab, to: &contents, in: Self.core, "emit API の移行",
      Mac.Activity(agent: "claude", state: .waiting, changedAt: minutesAgo(3)),
      showing: .conversation(Conversation(prompt: "emit API を新しいテーブルに移行して")))
    add(
      Mac.Request(
        id: Self.emitRequest.id, owner: .tab(Self.emitTab.id), agent: "claude",
        heading: "bin/rails db:migrate", raisedAt: minutesAgo(3), isAnswerable: true),
      on: Self.macBookPro, to: &contents, showing: .permission(SampleTexts.migration))
    if extra == .macOnlyWithoutScreen {
      contents.requests.append(
        Mac.Request(
          id: "subagent", owner: .tab(Self.emitTab.id), agent: "claude",
          heading: "rm -rf tmp/cache", raisedAt: minutesAgo(4), isAnswerable: false))
    }
    if extra == .secondRequest {
      add(
        Mac.Request(
          id: Self.adapterRequest.id, owner: .tab(Self.emitTab.id), agent: "claude",
          heading: "config/initializers/emit.rb", raisedAt: minutesAgo(2), isAnswerable: true),
        on: Self.macBookPro, to: &contents, showing: .permission(SampleTexts.adapter))
    }
    add(
      Self.docsTab, to: &contents, in: Self.core, "ドキュメント更新",
      Mac.Activity(
        agent: "claude",
        state: .done(message: "README と docs/emit.md に emit API の説明を追記し、PR #142 を作成しました。"),
        changedAt: minutesAgo(2)),
      showing: .conversation(
        Conversation(
          prompt: "emit API の説明を README と docs に追記して", response: SampleTexts.docsResponse)))
    add(
      Self.serverTab, to: &contents, in: Self.core, "~/dev/orbe",
      showing: .screen(SampleTexts.serverScreen))
  }

  private mutating func addGateway(to contents: inout Mac.Contents) {
    add(
      Self.gatewayTab, to: &contents, in: Self.gateway, "deploy スクリプトの整理",
      Mac.Activity(agent: "claude", state: .waiting, changedAt: minutesAgo(12)),
      showing: .conversation(Conversation(prompt: "deploy スクリプトを整理して")))
    add(
      Mac.Request(
        id: Self.gatewayRequest.id, owner: .tab(Self.gatewayTab.id), agent: "claude",
        heading: "dist/legacy は夜間の集計ジョブがまだ参照しています。これも削除しますか？",
        raisedAt: minutesAgo(12), isAnswerable: true),
      on: Self.macBookPro, to: &contents,
      showing: .questions(SampleTexts.cleanupQuestions, choices: [SampleTexts.interrupt]))
    add(
      Self.rateTab, to: &contents, in: Self.gateway, "レート制限の調査",
      Mac.Activity(agent: "claude", state: .idle, changedAt: minutesAgo(180)),
      showing: .conversation(
        Conversation(prompt: "429 が急に増えた原因を調べて", response: SampleTexts.rateResponse)))
  }

  private mutating func addGhostty(to contents: inout Mac.Contents, including extra: Extra?) {
    if case .macOnlyRequest(let screen) = extra {
      add(
        Self.cellTab, to: &contents, in: Self.ghostty, "セル描画の修正",
        Mac.Activity(agent: "codex", state: .waiting, changedAt: minutesAgo(6)),
        showing: .conversation(
          Conversation(prompt: "全角文字の右半分が欠けるのを直して"), screen: screen))
      contents.requests.append(
        Mac.Request(
          id: "cell", owner: .tab(Self.cellTab.id), agent: "codex",
          heading: "Would you like to run the following command?", raisedAt: minutesAgo(6),
          isAnswerable: false))
    }
    add(
      Self.rendererTab, to: &contents, in: Self.ghostty, "renderer のテスト追加",
      Mac.Activity(agent: "codex", state: .working, changedAt: minutesAgo(1)),
      showing: .screen(SampleTexts.rendererScreen))
    add(
      Self.zigTab, to: &contents, in: Self.ghostty, "~/dev/ghostty",
      showing: .screen(SampleTexts.zigScreen))
  }

  private mutating func addDocs(to contents: inout Mac.Contents, including extra: Extra?) {
    if extra == .macOnlyWithoutScreen {
      add(
        Self.buildTab, to: &contents, in: Self.docs, "ビルドの警告の解消",
        Mac.Activity(agent: "codex", state: .waiting, changedAt: minutesAgo(7)),
        showing: .conversation(Conversation(prompt: "ビルドの警告をなくして")))
      contents.requests.append(
        Mac.Request(
          id: "build", owner: .tab(Self.buildTab.id), agent: "codex",
          heading: "npm install --save-dev remark-lint", raisedAt: minutesAgo(7),
          isAnswerable: false))
      add(
        Mac.Request(
          id: "link", owner: .job(workspaceID: Self.docs.id, name: "リンク切れの確認"),
          agent: "codex", heading: "npx linkinator docs", raisedAt: minutesAgo(8),
          isAnswerable: false),
        on: Self.macBookPro, to: &contents, showing: .permission(SampleTexts.linkCheck))
    }
    add(
      Self.wordsTab, to: &contents, in: Self.docs, "用語の統一",
      Mac.Activity(agent: "agy", state: .working, changedAt: minutesAgo(4)),
      showing: .screen(SampleTexts.wordsScreen))
    add(
      Self.tocTab, to: &contents, in: Self.docs, "目次の自動生成",
      Mac.Activity(agent: "claude", state: .idle, changedAt: daysAgo(2)),
      showing: .conversation(
        Conversation(
          prompt: "目次を自動で作れるようにして",
          response: "ビルド時に見出しから目次を作るようにしました。PR #57 はマージ済みです。")))
  }

  private mutating func addMini(to contents: inout Mac.Contents, including extra: Extra?) {
    add(
      Mac.Request(
        id: Self.jobRequest.id,
        owner: .job(workspaceID: Self.docs.id, name: "依存パッケージの更新"), agent: "claude",
        heading: "git push origin deps/2026-12", raisedAt: minutesAgo(1), isAnswerable: true),
      on: Self.macMini, to: &contents, showing: .permission(SampleTexts.push))
    if extra == .otherPermissions {
      add(
        Mac.Request(
          id: Self.issueRequest.id, owner: .job(workspaceID: Self.core.id, name: "不具合の報告"),
          agent: "claude", heading: "mcp__github__create_issue", raisedAt: minutesAgo(1),
          isAnswerable: true),
        on: Self.macMini, to: &contents, showing: .permission(SampleTexts.createIssue))
      add(
        Mac.Request(
          id: Self.formatRequest.id, owner: .job(workspaceID: Self.docs.id, name: "書式の統一"),
          agent: "codex", heading: "docs/openapi.json", raisedAt: minutesAgo(1),
          isAnswerable: true),
        on: Self.macMini, to: &contents, showing: .permission(SampleTexts.format))
    }
    add(
      Self.releaseTab, to: &contents, in: Self.core, "リリース手順の見直し",
      Mac.Activity(agent: "codex", state: .idle, changedAt: daysAgo(1)),
      showing: .conversation(
        Conversation(
          prompt: "リリース手順を見直して、無駄があれば教えて", response: SampleTexts.releaseResponse)))
    add(
      Self.nightTab, to: &contents, in: Self.core, "夜間テストの失敗",
      Mac.Activity(agent: "claude", state: .working, changedAt: minutesAgo(6)),
      showing: .conversation(
        Conversation(
          prompt: "昨夜のテストが失敗した原因を調べて",
          response: "夜間テストの一覧を docs/nightly.md にまとめました。")))
    if extra == .plan {
      add(
        Self.reconnectTab, to: &contents, in: Self.remote, "自動再接続",
        Mac.Activity(agent: "claude", state: .waiting, changedAt: minutesAgo(5)),
        showing: .conversation(Conversation(prompt: "接続が切れても自動で戻るようにして")))
      add(
        Mac.Request(
          id: "reconnect", owner: .tab(Self.reconnectTab.id), agent: "claude",
          heading: "接続が切れたときの自動再接続", raisedAt: minutesAgo(5), isAnswerable: true),
        on: Self.macMini, to: &contents,
        showing: .plan(markdown: SampleTexts.reconnectPlan, choices: SampleTexts.planChoices))
    }
    add(
      Self.ciTab, to: &contents, in: Self.remote, "CI のエラー修正",
      Mac.Activity(agent: "agy", state: .done(message: nil), changedAt: minutesAgo(8)),
      showing: .screen(SampleTexts.ciScreen))
  }
}
