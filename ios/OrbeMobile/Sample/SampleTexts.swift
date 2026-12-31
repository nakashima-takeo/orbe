enum SampleTexts {
  static let interrupt = Choice(id: "interrupt", label: "中断", kind: .interrupt)

  static let cleanupQuestions = [
    Question(
      id: "0", header: "削除範囲",
      body: """
        deploy スクリプトの整理で、古いビルド成果物を削除しようとしています。dist はビルドし直せるので消しても問題ありませんが、dist/legacy だけは夜間の集計ジョブがまだ参照しています。

        legacy も消すと、今夜の集計ジョブが失敗します。ジョブの修正は別のリポジトリでの作業になり、レビューも必要なので、今日中には間に合いません。

        dist/legacy も削除しますか？
        """,
      options: [
        Question.Option(
          id: "0", label: "legacy は残す（推奨）",
          description: "集計ジョブに影響はありません。ジョブの修正後に、legacy を消す作業が残ります。空き容量は約 1.8 GB 増えます。"),
        Question.Option(
          id: "1", label: "legacy も削除する",
          description: "空き容量は約 2.1 GB 増えます。今夜の集計は失敗するので、明日の朝までにジョブの修正が必要です。"),
        Question.Option(
          id: "2", label: "何も削除しない", description: "影響はありません。空き容量は増えず、スクリプトの古い処理も残ります。"),
      ], allowsFreeText: true),
    Question(
      id: "1", header: "CI キャッシュ",
      body: """
        CI のキャッシュにも古い dist が残っています。このままだと、次の CI でも削除前のファイルが使われます。

        CI のキャッシュも削除しますか？
        """,
      options: [
        Question.Option(
          id: "0", label: "削除する（推奨）", description: "次回だけ、CI に約 10 分かかります（普段は約 4 分）。"),
        Question.Option(
          id: "1", label: "残す",
          description: "CI の所要時間は変わりません。古いファイルが原因で、手元と CI の結果が食い違うことがあります。"),
      ], allowsFreeText: true),
  ]

  static let permissionChoices = [
    Choice(id: "allow_once", label: "今回のみ許可", kind: .allowOnce),
    Choice(id: "allow_always", label: "常に許可（このプロジェクト）", kind: .allowAlways),
    Choice(id: "reject", label: "拒否", kind: .reject),
  ]

  static let migration = Permission(
    title: "bin/rails db:migrate",
    materials: [
      .diff(
        Diff(
          path: "db/migrate/0042_emit.rb",
          changes: Diff.Changes(
            added: 8, removed: 0,
            rows: [
              .context("  def change"),
              .added("    create_table :emit_events do |t|"),
              .added("      t.string :kind, null: false"),
              .added("      t.jsonb  :payload"),
              .added("    end"),
              .added("    create_table :emit_sources do |t|"),
              .added("      t.string :name, null: false"),
              .added("      t.timestamps"),
              .added("    end"),
              .context("  end"),
            ]))),
      .command(Excerpt(text: "bin/rails db:migrate")),
    ], choices: permissionChoices)

  static let adapter = Permission(
    title: "config/initializers/emit.rb",
    materials: [
      .diff(
        Diff(
          path: "config/initializers/emit.rb",
          changes: Diff.Changes(
            added: 1, removed: 1,
            rows: [
              .context("Emit.configure do |config|"),
              .removed("  config.adapter = :memory"),
              .added(
                "  config.adapter = PostgresAdapter.new(url: ENV.fetch(\"DATABASE_URL\"), pool: 5)"),
              .context("end"),
            ])))
    ], choices: permissionChoices + [interrupt])

  static let push = Permission(
    title: "git push origin deps/2026-12",
    materials: [.command(Excerpt(text: "git push origin deps/2026-12"))],
    choices: permissionChoices)

  static let createIssue = Permission(
    title: "mcp__github__create_issue",
    materials: [
      .arguments(
        Excerpt(
          text: """
            {
              "owner": "example",
              "repo": "orbe-core",
              "title": "夜間テストが時間切れで失敗する",
              "labels": ["bug"]
            }
            """))
    ], choices: permissionChoices)

  static let format = Permission(
    title: "42 ファイルの変更",
    materials: [
      .text(Excerpt(text: "API の定義と生成した文書を、新しい書式にそろえる")),
      .diff(Diff(path: "docs/openapi.json", isTruncated: true)),
    ], omittedMaterials: 41, choices: permissionChoices)

  static let linkCheck = Permission(
    title: "npx linkinator docs",
    materials: [.command(Excerpt(text: "npx linkinator docs"))], choices: [])

  static let scoped = Permission(
    title: "swift test --filter EmitTests", folder: "/Users/me/dev/orbe",
    materials: [.command(Excerpt(text: "swift test --filter EmitTests"))],
    choices: [
      Choice(id: "allow", label: "許可", kind: .allowOnce),
      Choice(
        id: "always", label: "今後も許可", kind: .allowAlways,
        description: """
          次の操作を、確認なしで実行するようになります。
          ・「swift test」で始まるすべてのコマンド
          保存先: /Users/me/dev/orbe/.claude/settings.local.json
          有効な範囲: このフォルダーで動く、すべての会話
          """),
      Choice(id: "reject", label: "拒否", kind: .reject),
      interrupt,
    ])

  static let checkQuestions = [
    Question(
      id: "0", header: "点検", body: "公開前に、どの点検を実行しますか？",
      options: [
        Question.Option(id: "0", label: "リンク切れ", description: "すべてのページを開いて確認します。約 3 分かかります。"),
        Question.Option(id: "1", label: "用語の表記", description: "用語集と違う表記を一覧にします。"),
        Question.Option(id: "2", label: "画像の代替文", description: "代替文の無い画像を一覧にします。"),
      ], allowsFreeText: true, allowsMultiple: true)
  ]

  static let planChoices = [
    Choice(
      id: "auto", label: "承認（編集は自動で許可）", kind: .allowAlways,
      description: "ファイルの編集と、作業フォルダーの中の作成・コピー・削除を、確認なしで実行するようになります。"),
    Choice(id: "ask", label: "承認（編集ごとに確認）", kind: .allowOnce),
    Choice(id: "revise", label: "修正を依頼", kind: .reject, requiresText: true),
  ]

  static let reconnectPlan = Plan(
    folder: "/Users/me/dev/orbe-ios", body: Excerpt(text: reconnectPlanText), choices: planChoices)

  private static let reconnectPlanText = """
    # 接続が切れたときの自動再接続

    電波が切れると、アプリを開き直すまで一覧が更新されない。切れたことを検知し、自動でつなぎ直す。

    ## 変更内容

    1. Connection.swift に、切断の検知と再接続を追加する。間隔は 1 秒から始め、最大 30 秒まで延ばす。
    2. 再接続したら、一覧を最初から受け取り直す。
    3. 再接続中は、一覧の上に「再接続中」と表示する。

    ## 変更しないもの

    通知の受信。接続とは別の経路で届くため、影響しない。

    ## 確認方法

    機内モードを 1 分オンにしてから戻し、一覧が自動で更新されることを確認する。
    """

  static let docsResponse = """
    README と docs/emit.md に emit API の説明を追記し、PR #142 を作成しました。

    - README: 使い方の例を追加
    - docs/emit.md: 引数の表を最新の実装に合わせて修正

    英語版の README はまだ更新していません。こちらも更新しますか？
    """

  static let dormantResponse = """
    起動時に、使っていない言語の文法もすべて読み込んでいるのが原因です。

    - 読み込み: 16 個で約 0.9 秒
    - 対応: 最初に開くファイルの文法だけを読み込む

    この対応で進めてよいですか？
    """

  static let rateResponse = """
    昨日のリリースで、リトライの間隔が 0 秒になっていました。失敗したリクエストがすぐに再送され、上限に達しています。

    - 原因の変更: #198 のリトライ処理
    - 影響: 14 時以降の全リクエスト

    間隔を元に戻せば解消します。まだコードは変更していません。
    """

  static let releaseResponse = """
    手順は 9 つあり、そのうち 2 つは CI と重複しています。

    - 手元でのテスト実行
    - バージョン番号の確認

    この 2 つは手順から外せます。
    """
}

extension SampleTexts {
  static let cellScreen = """
    › 全角文字の右半分が欠けるのを直して

    • 描画範囲が 1 セル分しか無いのが原因でした。
      全角文字だけ 2 セル分に広げました。

    • Ran zig build test -Dtest-filter=cell
      └ All 46 tests passed.

    Would you like to run the following command?

    $ git push origin fix/wide-cell

    › 1. Yes, proceed
      2. Yes, and don't ask again
      3. No, and tell Codex what to do
    """

  static let longCellScreen = """
    › 全角文字の右半分が欠けるのを直して

    • 描画の流れを確認します。

    • Explored
      └ Read cell.zig, Metal.zig, shaped.zig
        Search wide_char in src/renderer

    • 全角文字の幅が、背景では 2 セル、文字では
      1 セルとして扱われています。

    • Edited src/renderer/cell.zig (+6 -2)
        41    const cell = row.cells[x];
        42 -  const width = grid.cell_width;
        42 +  const width = switch (cell.wide) {
        43 +      .wide => grid.cell_width * 2,
        44 +      else => grid.cell_width,
        45 +  };
        46    const rect = bounds(x, y, width);

    • Ran zig build test -Dtest-filter=cell
      └ 45 passed, 1 failed.
        expected 16, found 8
        src/renderer/shaped.zig:118

    • 文字の形をまとめる処理でも、同じ幅を使う
      必要がありました。

    • Edited src/renderer/shaped.zig (+1 -1)
        118 -  .advance = grid.cell_width,
        118 +  .advance = cell.advance(grid),

    • Ran zig build test -Dtest-filter=cell
      └ All 46 tests passed.

    Would you like to run the following command?

    $ git push origin fix/wide-cell

    › 1. Yes, proceed
      2. Yes, and don't ask again
      3. No, and tell Codex what to do
    """

  static let blockedScreen = """
    › リンターを最新の版にして

    • 最新の版に更新し、警告を 12 件直しました。

    ❯ mise ls
    swiftlint  0.65.0  mise.toml

    ❯\u{20}
    """

  static let interruptedScreen = """
    ⎿  Interrupted · What should Claude do instead?

    ❯
    """

  static let ciScreen = """
    > CI が落ちてるので直して

    CI が通るようになりました。
    署名の設定に、期限切れの証明書が指定されていたのが原因です。

    - 新しい証明書に変更
    - 同じ設定を使っている 2 つのワークフローも修正

    まだコミットしていません。コミットしますか？
    """

  static let rendererScreen = """
    › renderer のテストを増やして。まず文字の折り返しから

    • 折り返しのテストを 4 件追加しました。
      全角文字の境界を確認しています。

    • Ran zig build test -Dtest-filter=wrap
      └ All 132 tests passed.

    • Working (1m 04s • esc to interrupt)
    """

  static let wordsScreen = """
    > ドキュメントの用語を揃えて

    「ログイン」と「サインイン」が混在しているので、
    「ログイン」に統一しています。

    Edit(docs/auth.md)
    Edit(docs/session.md)
    """

  static let serverScreen = """
    ❯ bin/rails server
    => Booting Puma
    => Rails 8.1.2 application starting in development
    * Listening on http://127.0.0.1:3000

    Started GET "/emit/events" for 127.0.0.1
    Processing by EmitEventsController#index as JSON
    Completed 200 OK in 18ms (Views: 2.1ms | ActiveRecord: 4.6ms)

    Started POST "/emit/events" for 127.0.0.1
    Processing by EmitEventsController#create as JSON
    Completed 422 Unprocessable Content in 9ms
    """

  static let zigScreen = """
    ❯ zig build test -Dtest-filter=renderer
    All 128 tests passed.

    ❯ git status --short
     M src/renderer/Metal.zig
     M src/renderer/cell.zig

    ❯\u{20}
    """
}
