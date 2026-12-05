import AppKit

private typealias Ink = Theme.Color

/// チェックの文と印。
enum PrCheckText {
  /// 様子ごとの数のうち、`except` を除いた 0 でないものを、成功 → 実行中 → スキップ → 失敗の順に `·` でつなぐ。
  static func counts(
    _ counts: GitHubPullRequestResults.CheckCounts, except: GitHubPullRequestResults.CheckState?,
    _ l10n: LocalizationStore
  ) -> String {
    let order: [(GitHubPullRequestResults.CheckState, L10nKey)] = [
      (.succeeded, .editorPrChecksSucceeded), (.running, .editorPrChecksRunning),
      (.skipped, .editorPrChecksSkipped), (.failed, .editorPrChecksFailed),
    ]
    return order.filter { $0.0 != except && counts[$0.0] > 0 }
      .map { l10n.format($0.1, counts[$0.0]) }.joined(separator: " · ")
  }

  /// 「所要時間 · ワークフローの名前」（実行中・時刻の無いチェックは所要時間を出さない）。
  static func meta(_ check: GitHubPullRequestResults.Check, _ language: Language) -> String {
    [check.duration.map { ElapsedText.duration($0, language: language) }, check.workflow]
      .compactMap { $0 }.joined(separator: " · ")
  }

  /// 重い順に並べたチェック（同じ様子の中は GitHub の並びのまま）。
  static func ordered(_ checks: [GitHubPullRequestResults.Check]) -> [GitHubPullRequestResults
    .Check]
  {
    checks.enumerated().sorted { ($0.element.state, $0.offset) < ($1.element.state, $1.offset) }
      .map(\.element)
  }

  static func glyph(_ state: GitHubPullRequestResults.CheckState) -> EditorGlyphs.Glyph {
    switch state {
    case .failed: EditorGlyphs.checksFailed
    case .running: EditorGlyphs.checksRunning
    case .succeeded, .skipped: EditorGlyphs.checkedOut
    }
  }

  static func color(_ state: GitHubPullRequestResults.CheckState) -> NSColor {
    switch state {
    case .failed: Ink.danger
    case .running: Ink.editorWaiting
    case .succeeded: Ink.success
    case .skipped: Ink.editorMuted
    }
  }

  /// 様子の印の画像（13）。
  @MainActor
  static func image(_ state: GitHubPullRequestResults.CheckState) -> NSImage {
    PrOverviewGlyphs.status(glyph(state), "check-\(state)", color(state))
  }
}
