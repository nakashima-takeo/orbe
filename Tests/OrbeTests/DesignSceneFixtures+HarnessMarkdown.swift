import Foundation

@testable import Orbe

/// ハーネス Markdown 描画の全要素・エッジケース確認用 fixture（合意済みデザイン見本準拠）。
@MainActor
extension DesignSceneFixtures {
  /// 見出し H1〜H6・非対称縦リズム・電紫インラインコード（折り返し/隣接/リンク内）・コードブロック（言語あり/なし/長行）。
  static func harnessMarkdownHeadingsAndCodeModel() -> HarnessStreamModel {
    let markdown = """
      # H1: ハーネス Markdown 描画仕様（19pt）

      通常の本文段落（14pt / 行高 1.68 / `textPrimary`）。**太字の強調**、*イタリックと Italic*、\
      ***太字斜体***、~~取り消し線~~、\
      そして許可された外部リンク https://docs.anthropic.com/en/api/overview と \
      [`リンク内コード`](https://example.com/code) と不許可リンク [禁止](vscode://file/etc/passwd) が混在しても\
      視覚バランスが崩れないことを確認します。

      折り返しと隣接エッジケース：`Sources/Orbe/Features/Harness/StreamUI/HarnessMarkdownView.swift` や \
      `/var/folders/jz/379yxrqs0bvbrhxc2y7nhxzm0000gn/T/claude-usage-cache.json`、さらに直接隣接 \
      `alpha`**`beta`** と空白挟み `gamma` `delta` です。通常テキストの docs/design/design-system.md:183 も\
      実在すればリンクになり、docs/removed.md や 12:30・16:9 は平文のままです。

      ## H2: セクション見出し（16.5pt・1px 下線）

      ### H3: 連続する小見出し（14.5pt・上余白を 10pt に圧縮）

      H2 の直後に H3 が来る場合は、通常の上余白（18pt）ではなく 10pt に詰めて親子関係を保ちます。

      #### H4: 中小見出し（14pt semibold）

      ##### H5: 補足見出し（13.5pt semibold）

      ###### H6: 最小見出し（13pt semibold）

      ```swift
      // 横幅を超える長いコード行は折り返さず、ブロック内だけ横スクロールしてレイアウトを保護する
      func evaluate(bucket: HarnessQuotaBucket, threshold: Double) -> HarnessQuotaVerdict {
        let windows = [bucket.fiveHour, bucket.sevenDay].compactMap { $0 }
        guard !windows.isEmpty else { return .available }
        return windows.contains { $0.utilization >= threshold } ? .thresholdReached : .available
      }
      ```

      ```json
      "five_hour": null,
      "seven_day": { "utilization_precise": 83.4, "resets_at": "2026-12-20T21:00:00+00:00" }
      ```

      言語指定なしのコードブロック：

      ```
      Sources/Orbe/Features/Harness/StreamUI/
      ├── HarnessMarkdown.swift
      ├── HarnessMarkdownInlineTextView.swift
      └── HarnessMarkdownView.swift
      ```
      """
    return harnessMarkdownSceneModel(
      prompt: "見出し H1〜H6・インラインコード・コードブロックを 1 画面で確認したい",
      reply: markdown,
      pendingReply: nil,
      existingFiles: [
        "Sources/Orbe/Features/Harness/StreamUI/HarnessMarkdownView.swift",
        "docs/design/design-system.md",
      ]
    )
  }

  /// 表（通常・日本語長文＋多列・右揃え数値）・3 段ネストリスト・2 桁番号リスト・タスクリスト・淡面引用・水平線・生成中キャレット。
  static func harnessMarkdownTablesListsQuotesModel() -> HarnessStreamModel {
    let markdown = """
      ## 表（多列・数値右揃え・インラインコード・日本語長文）

      | トークン | 用途と日本語の長い説明 | サイズ | 上余白 | 下余白 |
      | --- | --- | ---: | ---: | ---: |
      | `harnessMdH1` | 大見出し（下端 6pt パディング＋1px 下線） | 19pt | 28pt | 11pt |
      | `harnessMdH2` | セクション見出し（下端 5pt パディング＋1px 下線） | 16.5pt | 26pt | 9pt |
      | `harnessMdBody` | 長文の日本語説明が入っても短い数値列を押し潰さず、長文列だけ自然に折り返す | 14pt | 0pt | 14pt |
      | `docs/design/tokens.json` | 値の一覧。説明は docs/design/design-system.md にある | — | — | — |

      | 識別子 | 対象モジュール | 入力サイズ | 出力サイズ | 所要時間 | キャッシュ | 対象言語 | スクロール方式 | 備考 |
      | --- | --- | ---: | ---: | ---: | :---: | --- | --- | --- |
      | `case-01` | `HarnessMarkdownView` | 4.2 KB | 18 ブロック | 0.8 ms | HIT | Swift | 横スクロール | 多列時は横スクロールへ逃がす |
      | `case-02` | `HarnessMarkdownTableView` | 12.8 KB | 9 列 × 2 行 | 1.4 ms | MISS | JSON | 横スクロール | 1 列あたりの最小幅を保証する |

      ## リスト・番号付き（2桁揃え）・タスクリスト

      - レベル 0（塗り丸マーカー）
        - レベル 1（中抜き丸マーカー）
          - レベル 2（小四角マーカー）
      - 複数行に折り返すリスト項目でも、2 行目以降の左端が 1 行目の本文開始位置にピタッと揃い、視線がガタつきません。
      - 実装は Sources/Orbe/Features/Harness/StreamUI/HarnessMarkdownView.swift:42 にあります。

      9. 9 番目の項目（1 桁と 2 桁の右端が揃う確認）
      10. 10 番目の項目（`monospacedDigit` で桁ズレなし）
      11. 11 番目の項目

      - [x] 完了済みタスク（アクセント塗り＋チェック＋控えめ文字色）
      - [ ] 未完了タスク（枠のみ＋通常文字色）

      ## 引用と水平線

      > **設計契約:** 変換層は `PrCommentMarkdown` から分離し、PR コメントの描画・既存テストへ一切の影響を与えません\
      （[ストリームの仕様](docs/spec/agent/harness-stream.md)）。
      >
      > - 引用内のリストや `インラインコード` も同じ規則で描画します。

      ---

      水平線（`---`）の下の新しい話題。上下 22pt の余白と 1px の `surface1` で静かに区切ります。
      """
    let pending =
      "`HarnessQuotaEvaluatorTests` の全 14 件を確認しています。"
      + "`fiveHour == nil` かつ `sevenDay` 超過の境界ケースもカバー済みです。"
      + "判定の実装は Sources/Orbe/Features/Harness/HarnessQuotaEvaluator.swift:"
    return harnessMarkdownSceneModel(
      prompt: "表・ネストリスト・タスクリスト・引用・水平線・生成中キャレットを確認したい",
      reply: markdown,
      pendingReply: pending,
      existingFiles: [
        "Sources/Orbe/Features/Harness/HarnessQuotaEvaluator.swift",
        "Sources/Orbe/Features/Harness/StreamUI/HarnessMarkdownView.swift",
        "docs/design/design-system.md",
        "docs/design/tokens.json",
        "docs/spec/agent/harness-stream.md",
      ]
    )
  }

  /// 合意済みデザイン見本「実会話（Turn 1）」の再現シーン。
  static func harnessMarkdownConversationModel() -> HarnessStreamModel {
    let reply = """
      結論から言うと、Claude の使用量は取れています。欠けているのは 5 時間枠だけで、その原因は Anthropic 側が今は 5 時間枠を返していないことです。Orbe の不具合ではありません。

      ## 確認したこと

      ### 1. Orbe が持っている値

      このセッションで `ListModels` を呼ぶと、Claude の利用枠は `state: loaded` です。

      - `plan` 週間枠: 83%（リセット 12/20 21:00 UTC）
      - `seven_day_fable` (Fable 週間枠): 33%
      - 5 時間枠: なし

      ### 2. 取得元の API が返している値

      statusline スクリプト（`~/.claude/statusline.sh`）が同じ `api/oauth/usage` を呼んで `/tmp/claude-usage-cache.json` に残しています。

      ```json
      "five_hour": null,
      "seven_day": { "utilization_precise": 83.4, "resets_at": "2026-12-20T21:00:00+00:00" }
      ```

      ### 3. 途中の経路

      | 層 | 5h 枠 | 7d 枠 | 状態 |
      | --- | --- | ---: | --- |
      | Anthropic API | `null` | 83.4% | 正常応答 |
      | `HarnessACPQuotaProbe` | 欠落（そのまま省略） | 83% | `state: loaded` |
      | `UsageFooterStrip` | 非表示 | 83% | 仕様どおり |
      """
    return harnessMarkdownSceneModel(
      prompt: "なんでこのハーネスは claude の usage を取れてないんだろう",
      reply: reply,
      pendingReply: nil
    )
  }

  private static func harnessMarkdownSceneModel(
    prompt: String,
    reply: String,
    pendingReply: String?,
    existingFiles: [String] = []
  ) -> HarnessStreamModel {
    let cwd = "/Users/demo/github/orbe"
    let existing = Set(existingFiles.map { "\(cwd)/\($0)" })
    let sessions = [
      HarnessStreamSessionSummary(
        id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
        model: "claude-opus-4-7", state: pendingReply == nil ? .idle : .working)
    ]
    let entries: [HarnessEntry] = [
      .delivered(items: [
        HarnessDeliveredItem(kind: .human, summary: prompt, shown: prompt)
      ]),
      .message(text: reply),
      .outcome(
        .completed(
          waits: [], reportedTo: nil, held: false,
          meta: HarnessTurnMeta(kind: .claude, model: "claude-opus-4-7", durationMs: 24_300))),
    ]
    let pending: [String: [HarnessPendingEntry]] =
      pendingReply.map { ["s1": [.message(text: $0)]] } ?? [:]
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil),
      cwd: cwd,
      sessions: sessions,
      entriesBySession: ["s1": entries],
      pendingBySession: pending,
      previewNow: designOpenedAt,
      previewTurnStartedAt: harnessPreviewTurnStartedAt,
      usageStore: harnessPreviewUsageStore(),
      workingLocation: harnessWorkingLocation(),
      fileReferenceStore: HarnessFileReferenceStore(fileExists: { existing.contains($0) })
    )
    if pendingReply != nil {
      model.configurePreviewInteraction(isLive: true, hasRunningTurn: true)
    }
    return model
  }
}
