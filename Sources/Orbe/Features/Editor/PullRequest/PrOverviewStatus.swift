import SwiftUI

/// 概要の区分の見出し（`.sec`。上 16・最小の高さ 24・間 8・sans 12.5 semibold・primary）: 名前と、数（mono 11 medium・muted）、
/// 右端の字（sans 11.5・muted）。
struct PrOverviewSection: View {
  let title: String
  var count: Int?
  var note: String?

  var body: some View {
    HStack(spacing: Theme.Layout.editorPrSectionGap) {
      Text(title)
        .font(Font(Theme.Typography.editorPrSection))
        .foregroundStyle(Color.theme.textPrimary)
      if let count {
        Text("\(count)")
          .font(Font(Theme.Typography.editorPrSectionCount))
          .foregroundStyle(Color.theme.textMuted)
      }
      Spacer(minLength: 0)
      if let note {
        Text(note)
          .font(Font(Theme.Typography.editorPrSectionNote))
          .foregroundStyle(Color.theme.textMuted)
      }
    }
    .lineLimit(1)
    .frame(minHeight: Theme.Layout.editorPrSection)
    .padding(.top, Theme.Layout.editorPrSectionTop)
  }
}

/// 「状態」の区分（`.stb`。上 8・角丸 10・地 ink .045。行の間に線）: レビューの行とチェックの行、「すべて表示」を開いていれば
/// その下にチェックの一覧。結果をまだ読めていない間は項目名だけを出し、一度も読めずに失敗したら値に「取得できません」を出す。
/// 前に読めた結果が在れば、読みが失敗してもそれを出し続ける。
struct PrOverviewStatus: View {
  let panel: PrPanel
  let state: PullRequestState
  @Environment(\.localization) private var l10n

  var body: some View {
    let results = state.results
    VStack(alignment: .leading, spacing: 0) {
      PrOverviewSection(title: l10n.string(.editorPrStatus))
      VStack(spacing: 0) {
        PrStatusRow(label: l10n.string(.editorPrReview)) {
          if let results { PrReviewStatus(results: results) } else { unavailable }
        }
        PrStatusLine()
        PrStatusRow(label: l10n.string(.editorPrChecks)) {
          if let results { PrChecksStatus(panel: panel, results: results) } else { unavailable }
        }
        if let results, panel.isChecksOpen, !results.checks.isEmpty {
          PrStatusLine()
          PrCheckList(panel: panel, results: results)
        }
      }
      .background(
        RoundedRectangle(cornerRadius: Theme.Layout.editorPrStatusRadius)
          .fill(Color.theme.surfaceInk.opacity(Theme.Opacity.editorPrStatusGround))
      )
      .clipShape(RoundedRectangle(cornerRadius: Theme.Layout.editorPrStatusRadius))
      .padding(.top, Theme.Layout.editorPrStatusTop)
    }
  }

  /// 一度も読めずに失敗した値（読んでいる間は何も出さない）。
  @ViewBuilder private var unavailable: some View {
    if state.resultsFailure != nil {
      PrStatusValue(text: l10n.string(.editorPrResultsUnavailable), color: Color.theme.textMuted)
    }
  }
}

/// 状態の表の行（`.str`。最小の高さ 40・間 12・左 14 右 10・sans 12.5・textSecondary）: 項目名（`.stl`。幅 64・sans 11.5・
/// muted）と、値と詳細。表が狭ければ詳細が先に縮み、項目名・値・ボタンも入らなければ、行の右端で切れる。
private struct PrStatusRow<Content: View>: View {
  let label: String
  @ViewBuilder let content: () -> Content

  var body: some View {
    HStack(spacing: Theme.Layout.editorPrStatusGap) {
      Text(label)
        .font(Font(Theme.Typography.editorPrStatusLabel))
        .foregroundStyle(Color.theme.textMuted)
        .frame(width: Theme.Layout.editorPrStatusLabel, alignment: .leading)
      content()
      Spacer(minLength: 0)
    }
    .font(Font(Theme.Typography.editorPrStatusRow))
    .foregroundStyle(Color.theme.textSecondary)
    .lineLimit(1)
    .padding(.leading, Theme.Layout.editorPrStatusPadLeading)
    .padding(.trailing, Theme.Layout.editorPrStatusPadTrailing)
    .frame(
      minWidth: 0, maxWidth: .infinity, minHeight: Theme.Layout.editorPrStatusRow,
      alignment: .leading
    )
    .clipped()
  }
}

/// 状態の表の行の間の線（`.str+.str`）。
private struct PrStatusLine: View {
  var body: some View {
    Rectangle().fill(Color(nsColor: Theme.Color.editorPrStatusLine))
      .frame(height: Theme.Stroke.hairline)
  }
}

/// 状態の表の値（`.stv`。幅 152・semibold・間 7・印 13）。
private struct PrStatusValue: View {
  let text: String
  var glyph: EditorGlyphs.Glyph?
  let color: Color

  var body: some View {
    HStack(spacing: Theme.Layout.editorPrStatusValueGap) {
      if let glyph {
        EditorGlyphView(glyph: glyph, size: Theme.Layout.editorPrStatusGlyph, color: color)
      }
      Text(text).font(Font(Theme.Typography.editorPrStatusValue))
    }
    .foregroundStyle(color)
    .frame(width: Theme.Layout.editorPrStatusValue, alignment: .leading)
  }
}

/// レビューの行: 全体の判定と、承認か修正依頼をした人ごとの札（幅に収まらない札は右で切れる）。
private struct PrReviewStatus: View {
  let results: GitHubPullRequestResults
  @Environment(\.localization) private var l10n

  var body: some View {
    value
    HStack(spacing: Theme.Layout.editorPrStatusDetailGap) {
      ForEach(Array(results.opinions.enumerated()), id: \.offset) { _, opinion in
        PrReviewerChip(opinion: opinion)
      }
      if results.unreadOpinions > 0 {
        Text(l10n.format(.editorPrMoreReviewers, results.unreadOpinions))
          .foregroundStyle(Color.theme.textMuted)
      }
    }
    .fixedSize()
    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    .clipped()
  }

  @ViewBuilder private var value: some View {
    switch results.decision {
    case .approved:
      PrStatusValue(
        text: l10n.string(.editorPrApproved), glyph: EditorGlyphs.checkedOut,
        color: Color.theme.success)
    case .changesRequested:
      PrStatusValue(
        text: l10n.string(.editorPrChangesRequested), glyph: EditorGlyphs.changesRequestedStatus,
        color: Color.theme.stateWaiting)
    case .reviewRequired:
      PrStatusValue(text: l10n.string(.editorPrReviewRequired), color: Color.theme.textMuted)
    case nil:
      PrStatusValue(
        text: l10n.string(results.opinions.isEmpty ? .editorPrNoReviews : .editorPrNoDecision),
        color: Color.theme.textMuted)
    }
  }
}

/// レビュアーの札（`.rc`。高さ 22・左 3 右 10・丸・地 ink .07・primary・間 6）: 頭文字の丸と名前と状態（sans 11.5。承認は
/// success、修正依頼は stateWaiting）。
private struct PrReviewerChip: View {
  let opinion: GitHubPullRequestResults.Opinion
  @Environment(\.localization) private var l10n

  var body: some View {
    let approved = opinion.verdict == .approved
    HStack(spacing: Theme.Layout.editorPrReviewerChipGap) {
      PrAvatar(name: opinion.author)
      Text(opinion.author).foregroundStyle(Color.theme.textPrimary)
      Text(l10n.string(approved ? .editorPrApproved : .editorPrChangesRequested))
        .font(Font(Theme.Typography.editorPrReviewerState))
        .foregroundStyle(approved ? Color.theme.success : Color.theme.stateWaiting)
    }
    .padding(.leading, Theme.Layout.editorPrReviewerChipPadLeading)
    .padding(.trailing, Theme.Layout.editorPrReviewerChipPadTrailing)
    .frame(height: Theme.Layout.editorPrReviewerChip)
    .background(
      Capsule().fill(Color.theme.surfaceInk.opacity(Theme.Opacity.editorPrReviewerChip)))
  }
}

/// チェックの行: いちばん重い様子の数を値に、ほかの数と、失敗が在れば最初の失敗したチェックの名前（太字）と
/// 「所要時間 · ワークフローの名前」を詳細に出す（詳細は省かずに 1 行に並べ、幅に収まらなければ右で切れる）。右端に
/// 「ログを表示」（失敗したチェックの URL が web かメールの行き先のときだけ）と「すべて表示」（チェックが在るときだけ）。
private struct PrChecksStatus: View {
  let panel: PrPanel
  let results: GitHubPullRequestResults
  @Environment(\.localization) private var l10n

  var body: some View {
    let counts = results.checkCounts
    let failed = results.checks.first { $0.state == .failed }
    value(counts)
    HStack(spacing: Theme.Layout.editorPrStatusDetailGap) {
      let others = PrCheckText.counts(counts, except: counts.headline, l10n)
      if !others.isEmpty { Text(others) }
      if counts.headline == .failed, let failed {
        if !others.isEmpty { PrMutedDot() }
        PrCheckName(check: failed)
        if counts[.failed] > 1 {
          PrMutedDot()
          Text(l10n.format(.editorPrMoreChecks, counts[.failed] - 1))
            .foregroundStyle(Color.theme.textMuted)
        }
      }
    }
    .fixedSize()
    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    .clipped()
    if counts.headline == .failed,
      let url = failed?.url.flatMap({ UntrustedLink($0, localHosts: []).webURL })
    {
      EditorTextButton(title: l10n.string(.editorPrViewLog), style: .filled) {
        panel.onOpenURL(url)
      }
    }
    if counts.total > 0 {
      EditorTextButton(
        title: l10n.string(panel.isChecksOpen ? .editorPrCollapseChecks : .editorPrShowAllChecks)
      ) { panel.isChecksOpen.toggle() }
    }
  }

  @ViewBuilder private func value(_ counts: GitHubPullRequestResults.CheckCounts) -> some View {
    switch counts.headline {
    case .failed:
      PrStatusValue(
        text: l10n.format(.editorPrChecksFailed, counts[.failed]), glyph: EditorGlyphs.checksFailed,
        color: Color.theme.danger)
    case .running:
      PrStatusValue(
        text: l10n.format(.editorPrChecksRunning, counts[.running]),
        glyph: EditorGlyphs.checksRunning, color: Color.theme.stateWaiting)
    case .succeeded:
      PrStatusValue(
        text: l10n.format(.editorPrChecksSucceeded, counts[.succeeded]),
        glyph: EditorGlyphs.checkedOut, color: Color.theme.success)
    case .skipped:
      PrStatusValue(
        text: l10n.format(.editorPrChecksSkipped, counts[.skipped]), color: Color.theme.textMuted)
    case nil:
      PrStatusValue(text: l10n.string(.editorPrNoChecks), color: Color.theme.textMuted)
    }
  }
}

/// チェックの名前（medium・primary）と、弱い字の「所要時間 · ワークフローの名前」（どちらも無ければ出さない）。
private struct PrCheckName: View {
  let check: GitHubPullRequestResults.Check
  @Environment(\.localization) private var l10n

  var body: some View {
    Text(check.name)
      .font(Font(Theme.Typography.editorPrStatusStrong))
      .foregroundStyle(Color.theme.textPrimary)
    let meta = PrCheckText.meta(check, l10n.language)
    if !meta.isEmpty { Text(meta).foregroundStyle(Color.theme.textMuted) }
  }
}

/// 区切りの `·`（muted）。
private struct PrMutedDot: View {
  var body: some View {
    Text(verbatim: "·").foregroundStyle(Color.theme.textMuted)
  }
}

/// 「すべて表示」で開くチェックの一覧（行の高さ 32。値の列に揃える）: 行ごとに、様子の印・名前・「所要時間 · ワークフローの
/// 名前」・「ログを表示」（URL が web かメールの行き先のときだけ）。並びは失敗 → 実行中 → 成功 → スキップ。読んでいない
/// チェックが在れば、最後に「ほか N 件」（押すと GitHub のチェックのページ）。
private struct PrCheckList: View {
  let panel: PrPanel
  let results: GitHubPullRequestResults
  @Environment(\.localization) private var l10n

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ForEach(Array(PrCheckText.ordered(results.checks).enumerated()), id: \.offset) { _, check in
        row {
          EditorGlyphView(
            glyph: PrCheckText.glyph(check.state), size: Theme.Layout.editorPrStatusGlyph,
            color: PrCheckText.color(check.state))
          PrCheckName(check: check)
          Spacer(minLength: 0)
          if let url = check.url.flatMap({ UntrustedLink($0, localHosts: []).webURL }) {
            EditorTextButton(title: l10n.string(.editorPrViewLog)) { panel.onOpenURL(url) }
          }
        }
      }
      if results.unreadChecks > 0 {
        row {
          EditorTextButton(title: l10n.format(.editorPrMoreChecks, results.unreadChecks)) {
            guard let url = panel.state?.content.flatMap({ URL(string: $0.url + "/checks") })
            else { return }
            panel.onOpenURL(url)
          }
          Spacer(minLength: 0)
        }
      }
    }
  }

  private func row<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
    HStack(spacing: Theme.Layout.editorPrStatusDetailGap) { content() }
      .font(Font(Theme.Typography.editorPrStatusRow))
      .foregroundStyle(Color.theme.textSecondary)
      .lineLimit(1)
      .padding(
        .leading,
        Theme.Layout.editorPrStatusPadLeading + Theme.Layout.editorPrStatusLabel
          + Theme.Layout.editorPrStatusGap
      )
      .padding(.trailing, Theme.Layout.editorPrStatusPadTrailing)
      .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
      .frame(height: Theme.Layout.editorPrCheckRow)
      .clipped()
  }
}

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

  static func color(_ state: GitHubPullRequestResults.CheckState) -> Color {
    switch state {
    case .failed: Color.theme.danger
    case .running: Color.theme.stateWaiting
    case .succeeded: Color.theme.success
    case .skipped: Color.theme.textMuted
    }
  }
}
