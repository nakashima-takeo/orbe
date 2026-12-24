import Foundation

@testable import Orbe

/// 会話内検索の撮影と振る舞いの確認に使う会話。
extension DesignSceneFixtures {
  /// 長い会話の中で、見つけにくい場所にだけ現れる語。`harnessSearchLongEntries` に、並び順で 1 か所ずつある。
  static let harnessSearchNeedle = "sessionToken"

  /// 1 行に収まらず、末尾近くの語が省略されるコマンド。
  static let harnessSearchLongCommand =
    "swift test --filter AuthTests --filter RequestTests --filter RouteTests --filter StoreTests"
    + " --filter RefreshTests --enable-code-coverage --build-path .build/auth"
    + " && rg -n sessionToken Sources/App"

  static let harnessSearchLinkURL =
    "https://github.com/nakashima-takeo/orbe/blob/main/"
    + "Sources/Orbe/Features/Harness/StreamUI/HarnessSessionStreamView.swift?plain=1#L1-L120"

  /// 畳まれたログ・長い差分の右端・長いコード・広い表の右端の列・長い発話・省略されるコマンドの順に、語が 1 か所ずつ現れる会話。
  static let harnessSearchLongEntries: [HarnessEntry] =
    searchLogTurn() + searchDiffAndCodeTurn() + searchTableTurn() + searchLongRequestTurn()
    + [searchHuman("進め方の方針もまとめてください。")]

  /// 応答中の回答の書き出し。末尾の段落に語が 1 か所ある。
  static let harnessSearchReplyHead = """
    ## 方針

    認証の情報は、起動時に一度だけ読み、以後は値を持つ側から渡します。読み直しの契機を 1 か所に絞ると、失効の扱いが揃います。

    1. 保存先から読む処理を、起動の手順へ移します。
    2. 読んだ値を、要求を組み立てる側へ引数で渡します。
    3. 失効の応答を受けたときだけ、保存先から読み直します。

    参考にした実装は [会話ストリームの表示](\(harnessSearchLinkURL)) です。

    - 起動の手順が値を持つので、要求の側は保存先を知りません。
    - 失効の応答は 1 か所で受けるので、再試行は重なりません。

    呼び出し元が残っている間は、`sessionToken` を読む古い経路も動きます。
    """

  static let harnessSearchReplyTail = """


    ## 確認

    1. 起動の直後に、保存先を 1 回だけ読むこと。
    2. 失効の応答を受けた後に、保存先をもう 1 回読むこと。
    3. 並行した要求が、読み直しを重ねないこと。

    上の 3 つを単体テストで守り、実際のサーバーへの接続は統合テストで確かめます。
    """

  /// `reply` を応答している途中の長い会話。
  static func harnessSearchSource(
    reply: String, inquiries: [HarnessInquiry] = []
  ) -> HarnessStreamModel.PreviewSource {
    searchSource(
      entries: harnessSearchLongEntries, pending: [.message(text: reply)], inquiries: inquiries)
  }

  /// `reply` が確定した長い会話。
  static func harnessSearchCompletedSource(reply: String) -> HarnessStreamModel.PreviewSource {
    searchSource(
      entries: harnessSearchLongEntries + [
        .message(text: reply), searchTurnMeta(durationMs: 33_000),
      ], pending: [], inquiries: [])
  }

  /// `request` を送り、`reply` が返った会話。
  static func harnessSearchRequestSource(
    request: String, reply: String = "分かれている箇所を直しました。"
  ) -> HarnessStreamModel.PreviewSource {
    searchSource(
      entries: [searchHuman(request), .message(text: reply)], pending: [], inquiries: [])
  }

  /// `outputs` を順に出力したコマンドが、1 つの作業まとめ行に並ぶ会話。
  static func harnessSearchStepsSource(outputs: [String]) -> HarnessStreamModel.PreviewSource {
    let steps = outputs.enumerated().map { index, output in
      HarnessEntry.tool(
        searchTool(
          "step-\(index)", title: "make step-\(index)", kind: "execute", output: output))
    }
    return searchSource(
      entries: [searchHuman("手順を順に実行してください。")] + steps, pending: [], inquiries: [])
  }

  /// 中ほどに語がある `lines` 行のコードと、語がある小さな表の応答を、`turns` 回繰り返した会話。
  static func harnessSearchTallCodeSource(
    lines: Int, turns: Int = 3
  ) -> HarnessStreamModel.PreviewSource {
    let code = (1...lines).map { line in
      line == lines / 2
        ? "guard let token = store.sessionToken else { return }" : "steps.append(\(line))"
    }
    let table = "| 経路 | 値 |\n|---|---|\n| 一覧 | `sessionToken` |"
    let entries = (1...turns).flatMap { turn in
      [
        searchHuman("手順 \(turn) のコードを見せてください。"),
        .message(text: "```swift\n\(code.joined(separator: "\n"))\n```"),
        searchHuman("手順 \(turn) の値を表にしてください。"),
        .message(text: table),
      ]
    }
    return searchSource(entries: entries, pending: [], inquiries: [])
  }

  /// `titles` のコマンドを順に実行した会話。
  static func harnessSearchCommandsSource(titles: [String]) -> HarnessStreamModel.PreviewSource {
    let steps = titles.enumerated().map { index, title in
      HarnessEntry.tool(
        searchTool("command-\(index)", title: title, kind: "execute", output: ""))
    }
    return searchSource(
      entries: [searchHuman("手順を順に実行してください。")] + steps, pending: [], inquiries: [])
  }

  /// `path` のファイルを直した会話。
  static func harnessSearchDiffSource(
    path: String, newText: String = "let a = 2\n"
  ) -> HarnessStreamModel.PreviewSource {
    let edit = HarnessToolEntry(
      id: "path-edit", title: "edit", kind: "edit", status: .completed,
      content: [.diff(path: path, oldText: "let a = 1\n", newText: newText)], output: "")
    return searchSource(
      entries: [searchHuman("値を直してください。"), .tool(edit)], pending: [], inquiries: [])
  }

  /// 「対象」が親に 3 か所、子に 2 か所ある、1 画面に収まる 2 つのセッション。
  static func harnessSearchTwoSessionsSource() -> HarnessStreamModel.PreviewSource {
    var source = HarnessStreamModel.PreviewSource(
      screenMode: .stream(banner: nil), cwd: "/Users/demo/github/orbe",
      sessions: [
        harnessLiveSession("s1", seq: 1, state: .idle),
        harnessLiveSession("s2", seq: 2, parentId: "s1", role: "worker", state: .idle),
      ],
      entriesBySession: [
        "s1": [searchHuman("対象を挙げてください。"), .message(text: "対象 A と対象 B です。")],
        "s2": [searchHuman("確かめてください。"), .message(text: "対象 A を読み、対象 B と比べました。")],
      ],
      pendingBySession: [:], activeGroupsByParent: [:], inquiries: [], waitsBySession: [:],
      previewNow: designOpenedAt, workingLocation: harnessWorkingLocation())
    source.isLiveOverride = true
    return source
  }

  private static func searchSource(
    entries: [HarnessEntry], pending: [HarnessPendingEntry], inquiries: [HarnessInquiry]
  ) -> HarnessStreamModel.PreviewSource {
    var source = HarnessStreamModel.PreviewSource(
      screenMode: .stream(banner: nil), cwd: "/Users/demo/github/orbe",
      sessions: [harnessLiveSession("s1", seq: 1, state: pending.isEmpty ? .idle : .working)],
      entriesBySession: ["s1": entries], pendingBySession: ["s1": pending],
      activeGroupsByParent: [:], inquiries: inquiries, waitsBySession: [:],
      previewNow: designOpenedAt, workingLocation: harnessWorkingLocation())
    source.isLiveOverride = true
    source.hasRunningTurn = !pending.isEmpty
    return source
  }

  /// 発話・本文・表・コードのそれぞれに「検索」が現れる短い会話。
  static func harnessSearchOverviewModel() -> HarnessStreamModel {
    harnessLiveStageModel(
      sessions: [harnessLiveSession("s1", seq: 1, state: .idle)],
      entriesBySession: ["s1": searchOverviewEntries()], hasRunningTurn: false)
  }

  // MARK: - 長い会話

  private static func searchLogTurn() -> [HarnessEntry] {
    let lines = (1...36).map { line in
      line == 24
        ? "Sources/App/Auth.swift:88: let token = store.sessionToken"
        : "Sources/App/Module\(line).swift:\(line * 7): request(path: \"/v1/items/\(line)\")"
    }
    return [
      searchHuman("認証の情報を読んでいる箇所を洗い出してください。"),
      .tool(searchTool("log-read", title: "Auth.swift", kind: "read", output: "struct Auth { … }")),
      .tool(
        searchTool(
          "log-grep", title: "rg -n request Sources/App", kind: "execute",
          output: lines.joined(separator: "\n"))),
      .message(text: "読んでいる箇所は 1 つでした。要求を組み立てる側から直接読んでいます。"),
      searchTurnMeta(durationMs: 21_400),
    ]
  }

  private static func searchDiffAndCodeTurn() -> [HarnessEntry] {
    var old = (1...48).map { "  static let route\($0) = Route(path: \"/v1/items/\($0)\")" }
    var new = old
    old[30] = "  let headers = Headers()"
    new[30] =
      "  let headers = Headers(accept: .json, language: .preferred, trace: .enabled, cache: .none,"
      + " retry: .afterRefresh, authorization: .bearer(store.sessionToken))"
    let code = (1...52).map { line in
      line == 30
        ? "  guard let token = store.sessionToken else { return .signedOut }"
        : "  steps.append(.init(index: \(line), name: \"step-\(line)\"))"
    }
    return [
      searchHuman("要求の組み立てを直して、起動の手順も見せてください。"),
      .tool(
        HarnessToolEntry(
          id: "diff-edit", title: "Request.swift", kind: "edit", status: .completed,
          content: [
            .diff(
              path: "Sources/App/Request.swift", oldText: old.joined(separator: "\n") + "\n",
              newText: new.joined(separator: "\n") + "\n")
          ], output: "")),
      .message(text: "起動の手順は次のとおりです。\n\n```swift\n\(code.joined(separator: "\n"))\n```"),
      searchTurnMeta(durationMs: 48_200),
    ]
  }

  private static func searchTableTurn() -> [HarnessEntry] {
    let headers = [
      "要求を送る経路", "保存先を読む時機", "値を保つ保存先", "失効の応答の扱い", "並行した要求の扱い", "記録に残す内容", "担当する部品", "値の渡し方",
    ]
    let row = { (name: String, passing: String) in
      "| \(name) | 起動の手順の最初に 1 回だけ | キーチェーンの共有項目 | 応答を受けてから読み直す"
        + " | 先に始めた読み直しを待つ | 失敗だけを記録する | 認証の部品 | \(passing) |"
    }
    let table = [
      "| " + headers.joined(separator: " | ") + " |",
      "|" + headers.map { _ in "---|" }.joined(),
      row("一覧", "引数"), row("詳細", "`sessionToken` の値"), row("更新", "引数"),
    ]
    return [
      searchHuman("経路ごとの違いを表にしてください。"),
      .message(text: "経路ごとの違いです。\n\n" + table.joined(separator: "\n")),
      searchTurnMeta(durationMs: 12_900),
    ]
  }

  private static func searchLongRequestTurn() -> [HarnessEntry] {
    let request = (1...34).map { line in
      line == 19
        ? "\(line). 古い経路が sessionToken を読む間は、両方の経路の結果を比べてください。"
        : "\(line). 項目 \(line) の要求は、起動の手順が終わってから送ってください。"
    }
    return [
      searchHuman(request.joined(separator: "\n")),
      .tool(searchTool("cmd-read", title: "Route.swift", kind: "read", output: "enum Route { … }")),
      .tool(
        searchTool(
          "cmd-test", title: harnessSearchLongCommand, kind: "execute", output: "Executed 42 tests")
      ),
      .message(text: "両方の経路の結果は一致しました。"),
      searchTurnMeta(durationMs: 95_300),
    ]
  }

  // MARK: - 短い会話

  private static func searchOverviewEntries() -> [HarnessEntry] {
    [
      searchHuman("一覧の絞り込みを直してください。"),
      .message(text: "絞り込みの条件を 1 か所にまとめました。"),
      searchTurnMeta(durationMs: 9_200),
      searchHuman("検索の結果が空のときの表示も直してください。"),
      .message(text: "空の結果には案内文を出すようにしました。"),
      searchTurnMeta(durationMs: 14_100),
      searchHuman("検索の挙動を表とコードで説明してください。"),
      .message(
        text: """
          **検索**は語を打ち終えてから始まり、結果は会話の順に並びます。

          | 操作 | 動き |
          |---|---|
          | 語を打つ | 検索の件数と色だけが変わる |
          | 次へ進む | 一致のある行を開いて表示する |

          ```swift
          // 検索を始めるまでの待ち時間
          let delay = Duration.milliseconds(100)
          ```

          閉じると、色と件数は消えます。
          """),
      searchTurnMeta(durationMs: 18_700),
    ]
  }

  // MARK: - 部品

  private static func searchHuman(_ text: String) -> HarnessEntry {
    .delivered(items: [HarnessDeliveredItem(kind: .human, summary: text, shown: text)])
  }

  private static func searchTool(
    _ id: String, title: String, kind: String, output: String
  ) -> HarnessToolEntry {
    HarnessToolEntry(
      id: id, title: title, kind: kind, status: .completed, content: [], output: output)
  }

  private static func searchTurnMeta(durationMs: Int) -> HarnessEntry {
    .outcome(
      .completed(
        waits: [], reportedTo: nil, held: false,
        meta: HarnessTurnMeta(kind: .claude, model: "claude-opus-4-6", durationMs: durationMs)))
  }
}
