import Foundation

struct SampleData {
  enum Extra: Equatable {
    case plan, macOnlyRequest(screen: String), macOnlyWithoutScreen, secondRequest, otherPermissions
    case multipleChoice, scopedPermission, backgroundOnMac, blockedTab, dormantTab, olderResponse
  }

  var macs: [Mac] = []
  private(set) var conversations: [TabRef: Conversation] = [:]
  var screens: [TabRef: String] = [:]
  private(set) var requestContents: [RequestRef: RequestContent] = [:]
  var startContents: [StartRef: Mac.Start.Content] = [:]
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
    addUnavailable(to: &pro, including: extra)
    var mini = Mac.Contents(workspaces: [Self.core, Self.remote, Self.docs, Self.home])
    addMini(to: &mini, including: extra)
    addAnswerable(to: &pro, &mini, including: extra)
    macs = [
      Mac(
        id: Self.macBookPro, name: "MacBook Pro", link: .connected, contents: pro,
        offersWorktrees: true, offersQueue: true),
      Mac(
        id: Self.macMini, name: "Mac mini",
        link: isMacMiniOffline
          ? .unreachable(.macAbsent, lastConnected: today(14, 38)) : .connected,
        contents: mini, offersWorktrees: true, offersQueue: true),
    ]
  }
}

extension SampleData {
  static let macBookPro = UUID()
  static let macMini = UUID()

  static let registration = Registration(
    macID: UUID(), macName: "Mac Studio", code: "orbe-register:1:sample")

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
  static let blockedTab = TabRef(mac: macBookPro, id: 12)
  static let dormantTab = TabRef(mac: macBookPro, id: 13)
  static let olderTab = TabRef(mac: macBookPro, id: 14)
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
  static let checksRequest = RequestRef(mac: macMini, id: "checks")
  static let scopedRequest = RequestRef(mac: macBookPro, id: "scoped")
  static let backgroundRequest = RequestRef(mac: macBookPro, id: "background")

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

  private struct Agent {
    let name: String
    let state: Mac.AgentState
    let since: Date

    init(_ name: String, _ state: Mac.AgentState, _ since: Date) {
      self.name = name
      self.state = state
      self.since = since
    }
  }

  private mutating func add(
    _ ref: TabRef, to contents: inout Mac.Contents, in workspace: Mac.Workspace, _ title: String,
    kind: Mac.TabKind = .terminal,
    _ agent: Agent? = nil,
    _ conversation: Conversation? = nil, screen: String? = nil
  ) {
    let acceptsInstruction =
      switch agent?.state {
      case .done, .idle: true
      case .waiting, .working, nil: false
      }
    contents.tabs.append(
      Mac.Tab(
        id: ref.id, workspaceID: workspace.id, title: title, kind: kind, agent: agent?.name,
        activity: agent.map { Mac.Activity(state: $0.state, changedAt: $0.since) },
        acceptsInstruction: acceptsInstruction))
    conversations[ref] = conversation
    screens[ref] = screen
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
      Agent("claude", .waiting, minutesAgo(3)),
      Conversation("emit API を新しいテーブルに移行して"))
    add(
      Mac.Request(
        id: Self.emitRequest.id, owner: .tab(Self.emitTab.id), agent: "claude",
        heading: "bin/rails db:migrate", raisedAt: minutesAgo(3), isAnswerable: true),
      on: Self.macBookPro, to: &contents, showing: .permission(SampleTexts.migration))
    if extra == .secondRequest {
      add(
        Mac.Request(
          id: Self.adapterRequest.id, owner: .tab(Self.emitTab.id), agent: "claude",
          heading: "config/initializers/emit.rb", raisedAt: minutesAgo(2), isAnswerable: true),
        on: Self.macBookPro, to: &contents, showing: .permission(SampleTexts.adapter))
    }
    add(
      Self.docsTab, to: &contents, in: Self.core, "ドキュメント更新",
      Agent(
        "claude", .done(message: "README と docs/emit.md に emit API の説明を追記し、PR #142 を作成しました。"),
        minutesAgo(2)
      ),
      Conversation("emit API の説明を README と docs に追記して", response: SampleTexts.docsResponse))
    add(
      Self.serverTab, to: &contents, in: Self.core, "~/dev/orbe",
      screen: SampleTexts.serverScreen)
  }

  private mutating func addGateway(to contents: inout Mac.Contents) {
    add(
      Self.gatewayTab, to: &contents, in: Self.gateway, "deploy スクリプトの整理",
      Agent("claude", .waiting, minutesAgo(12)),
      Conversation("deploy スクリプトを整理して"))
    add(
      Mac.Request(
        id: Self.gatewayRequest.id, owner: .tab(Self.gatewayTab.id), agent: "claude",
        heading: "dist/legacy は夜間の集計ジョブがまだ参照しています。これも削除しますか？",
        raisedAt: minutesAgo(12), isAnswerable: true),
      on: Self.macBookPro, to: &contents,
      showing: .questions(
        Questions(items: SampleTexts.cleanupQuestions, choices: [SampleTexts.interrupt])))
    add(
      Self.rateTab, to: &contents, in: Self.gateway, "レート制限の調査",
      Agent("claude", .idle, minutesAgo(180)),
      Conversation("429 が急に増えた原因を調べて", response: SampleTexts.rateResponse))
  }

  private mutating func addGhostty(to contents: inout Mac.Contents, including extra: Extra?) {
    if case .macOnlyRequest(let screen) = extra {
      add(
        Self.cellTab, to: &contents, in: Self.ghostty, "セル描画の修正",
        Agent("codex", .waiting, minutesAgo(6)),
        Conversation("全角文字の右半分が欠けるのを直して"), screen: screen)
      contents.requests.append(
        Mac.Request(
          id: "cell", owner: .tab(Self.cellTab.id), agent: "codex",
          heading: "Would you like to run the following command?", raisedAt: minutesAgo(6),
          isAnswerable: false))
    }
    add(
      Self.rendererTab, to: &contents, in: Self.ghostty, "renderer のテスト追加",
      Agent("codex", .working, minutesAgo(1)),
      Conversation("renderer のテストを増やして。まず文字の折り返しから"))
    add(
      Self.zigTab, to: &contents, in: Self.ghostty, "~/dev/ghostty",
      screen: SampleTexts.zigScreen)
  }

  private mutating func addDocs(to contents: inout Mac.Contents, including extra: Extra?) {
    if extra == .macOnlyWithoutScreen {
      add(
        Self.buildTab, to: &contents, in: Self.docs, "ビルドの警告の解消", kind: .harness,
        Agent("codex", .waiting, minutesAgo(7)),
        Conversation("ビルドの警告をなくして"))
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
      Agent("agy", .working, minutesAgo(4)),
      Conversation("ドキュメントの用語を揃えて"))
    add(
      Self.tocTab, to: &contents, in: Self.docs, "目次の自動生成",
      Agent("claude", .idle, daysAgo(2)),
      Conversation("目次を自動で作れるようにして", response: "ビルド時に見出しから目次を作るようにしました。PR #57 はマージ済みです。"))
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
      Agent("codex", .idle, daysAgo(1)),
      Conversation("リリース手順を見直して、無駄があれば教えて", response: SampleTexts.releaseResponse))
    add(
      Self.nightTab, to: &contents, in: Self.core, "夜間テストの失敗",
      Agent("claude", .working, minutesAgo(6)),
      Conversation(
        "昨夜のテストが失敗した原因を調べて", response: "夜間テストの一覧を docs/nightly.md にまとめました。",
        answersPrompt: false))
    if extra == .plan {
      add(
        Self.reconnectTab, to: &contents, in: Self.remote, "自動再接続",
        Agent("claude", .waiting, minutesAgo(5)),
        Conversation("接続が切れても自動で戻るようにして"))
      add(
        Mac.Request(
          id: "reconnect", owner: .tab(Self.reconnectTab.id), agent: "claude",
          heading: "接続が切れたときの自動再接続", raisedAt: minutesAgo(5), isAnswerable: true),
        on: Self.macMini, to: &contents,
        showing: .plan(SampleTexts.reconnectPlan))
    }
    add(
      Self.ciTab, to: &contents, in: Self.remote, "CI のエラー修正",
      Agent("agy", .done(message: nil), minutesAgo(8)),
      Conversation("CI が落ちてるので直して"), screen: SampleTexts.ciScreen)
  }
}

extension SampleData {
  private mutating func addAnswerable(
    to pro: inout Mac.Contents, _ mini: inout Mac.Contents, including extra: Extra?
  ) {
    if extra == .multipleChoice {
      add(
        Mac.Request(
          id: Self.checksRequest.id, owner: .job(workspaceID: Self.docs.id, name: "公開前の点検"),
          agent: "codex", heading: "公開前に、どの点検を実行しますか？", raisedAt: minutesAgo(1),
          isAnswerable: true),
        on: Self.macMini, to: &mini,
        showing: .questions(
          Questions(
            folder: "/Users/me/dev/docs-site", items: SampleTexts.checkQuestions,
            choices: [SampleTexts.interrupt])))
    }
    if extra == .scopedPermission {
      add(
        Mac.Request(
          id: Self.scopedRequest.id,
          owner: .background(tab: Self.emitTab.id, folder: "/Users/me/dev/orbe"), agent: "claude",
          heading: "swift test --filter EmitTests", raisedAt: minutesAgo(1), isAnswerable: true),
        on: Self.macBookPro, to: &pro, showing: .permission(SampleTexts.scoped))
    }
    if extra == .backgroundOnMac {
      pro.requests.append(
        Mac.Request(
          id: Self.backgroundRequest.id,
          owner: .background(tab: Self.emitTab.id, folder: "/Users/me/dev/orbe"), agent: "claude",
          heading: "swift test --filter EmitTests", raisedAt: minutesAgo(1), isAnswerable: false))
    }
  }

  private mutating func addUnavailable(to contents: inout Mac.Contents, including extra: Extra?) {
    switch extra {
    case .blockedTab:
      add(
        Self.blockedTab, to: &contents, in: Self.core, "リンターの更新",
        Agent("codex", .idle, minutesAgo(40)), Conversation("リンターを最新の版にして"),
        screen: SampleTexts.blockedScreen)
      contents.tabs[contents.tabs.count - 1].acceptsInstruction = false
    case .dormantTab:
      add(
        Self.dormantTab, to: &contents, in: Self.core, "起動時間の短縮", nil,
        Conversation("起動に時間がかかる原因を調べて", response: SampleTexts.dormantResponse))
      contents.tabs[contents.tabs.count - 1].agent = "claude"
      contents.tabs[contents.tabs.count - 1].isDormant = true
      contents.tabs[contents.tabs.count - 1].acceptsInstruction = true
    case .olderResponse:
      var conversation = Conversation(
        "今度は、設定画面の文言を見直して。長い説明は 2 行までに収めて", response: SampleTexts.docsResponse)
      conversation.prompt?.isTruncated = true
      conversation.response?.text.isTruncated = true
      conversation.response?.answersPrompt = false
      conversation.message = "API のエラーで停止しました。"
      add(
        Self.olderTab, to: &contents, in: Self.core, "文言の見直し",
        Agent("claude", .done(message: conversation.message), minutesAgo(1)), conversation)
    default: break
    }
  }
}

extension Conversation {
  init(_ prompt: String, response: String? = nil, answersPrompt: Bool = true) {
    self.init(
      prompt: Excerpt(text: prompt),
      response: response.map { Response(text: Excerpt(text: $0), answersPrompt: answersPrompt) })
  }
}
