import AppKit
import OrbeEditorCore

private typealias Size = Theme.Layout
private typealias Ink = Theme.Color
private typealias Fonts = Theme.Typography

/// 概要の「状態」と区分の見出し。
extension PrOverviewPicture {
  /// 区分の見出し（`.sec`。上 16・高さ 24・間 8・sans 12.5 semibold・primary）を上端 `top` に置いたときの要素と下端。
  /// 見出しの中身は、名前、数（mono 11 medium・muted）、右端の字（sans 11.5・muted）。
  static func sectionTitle(
    _ title: String, count: Int?, note: String?, top: CGFloat, width: CGFloat
  ) -> (elements: [ZoneElement], bottom: CGFloat) {
    var elements: [ZoneElement] = []
    let rowTop = top + Size.editorPrSectionTop
    let noteFont = Fonts.editorPrSectionNote
    let noteWidth = note.map { PrCommentStyle.width($0, noteFont) } ?? 0
    var strip = Strip(
      top: rowTop, height: Size.editorPrSection,
      right: width - (note == nil ? 0 : noteWidth + Size.editorPrSectionGap))
    strip.text(title, Fonts.editorPrSection, Ink.textPrimary)
    if let count {
      strip.gap(Size.editorPrSectionGap)
      strip.text("\(count)", Fonts.editorPrSectionCount, Ink.editorMuted)
    }
    elements += strip.elements
    if let note, noteWidth <= width {
      var right = Strip(top: rowTop, height: Size.editorPrSection, right: width)
      right.label(note, noteFont, Ink.editorMuted, x: width - noteWidth)
      elements += right.elements
    }
    return (elements, rowTop + Size.editorPrSection)
  }

  /// 「状態」の区分（`.stb`。上 8・角丸 10・地 ink .045。行の間に線）: レビューの行とチェックの行、「すべて表示」を開いていれば
  /// その下にチェックの一覧。結果をまだ GitHub から取得できていない間は項目名だけを出し、一度も取得できずに失敗したら値に「取得できません」を出す。
  static func status(
    _ status: PrOverviewValue.Status, hovered: PrOverviewControl?, width: CGFloat,
    language: Language
  ) -> Section {
    let l10n = LocalizationStore(language: language)
    let title = sectionTitle(
      l10n.string(.editorPrStatus), count: nil, note: nil, top: 0, width: width)
    let tableTop = title.bottom + Size.editorPrStatusTop
    var rows = StatusRows(width: width, hovered: hovered, l10n: l10n, y: tableTop)
    let results = status.results
    rows.row(label: l10n.string(.editorPrReview)) { strip, detail in
      if let results {
        StatusRows.review(results, l10n, value: &strip, detail: &detail)
      } else if status.failed {
        StatusRows.unavailable(l10n, &strip)
      }
    }
    rows.line()
    rows.row(label: l10n.string(.editorPrChecks)) { strip, detail in
      if let results {
        StatusRows.checks(results, l10n, value: &strip, detail: &detail)
      } else if status.failed {
        StatusRows.unavailable(l10n, &strip)
      }
    } buttons: {
      results.map { StatusRows.checkButtons($0, open: status.checksOpen, l10n) } ?? []
    }
    if let results, status.checksOpen, !results.checks.isEmpty {
      rows.line()
      rows.checkList(results)
    }
    let ground = ZoneBox(
      frame: CGRect(x: 0, y: tableTop, width: width, height: rows.y - tableTop),
      radius: .init(Size.editorPrStatusRadius),
      fill: Ink.surfaceInk.withAlphaComponent(Theme.Opacity.editorPrStatusGround))
    return Section(
      layer: ZoneLayer(elements: [.box(ground)] + title.elements + rows.elements), height: rows.y)
  }
}

/// 状態の表の行を上から積む。行（`.str`。最小の高さ 40・間 12・左 14 右 10・sans 12.5・textSecondary）は、項目名（`.stl`。
/// 幅 64・sans 11.5・muted）・値（幅 152）・詳細・右端のボタン。表が狭ければ詳細が先に縮み、項目名・値・ボタンも入らなければ、
/// 行の右端で切れる。
@MainActor
private struct StatusRows {
  /// 行の右端のボタン——押せる場所・字・地つきか。
  struct Button {
    let control: PrOverviewControl
    let title: String
    let filled: Bool
  }

  let width: CGFloat
  let hovered: PrOverviewControl?
  let l10n: LocalizationStore
  var y: CGFloat
  var elements: [ZoneElement] = []

  init(width: CGFloat, hovered: PrOverviewControl?, l10n: LocalizationStore, y: CGFloat) {
    self.width = width
    self.hovered = hovered
    self.l10n = l10n
    self.y = y
  }

  private var right: CGFloat { width - Size.editorPrStatusPadTrailing }
  private var valueLeft: CGFloat {
    Size.editorPrStatusPadLeading + Size.editorPrStatusLabel + Size.editorPrStatusGap
  }

  /// 行 1 つ。`content` は値（幅 152 の帯）と詳細（残りの幅の帯）に部品を置く。
  mutating func row(
    label: String, _ content: (inout Strip, inout Strip) -> Void,
    buttons: () -> [Button] = { [] }
  ) {
    let height = Size.editorPrStatusRow
    let gap = Size.editorPrStatusGap
    var head = Strip(top: y, height: height, right: right, x: Size.editorPrStatusPadLeading)
    head.text(
      PrCommentPicture.truncated(
        label, font: Fonts.editorPrStatusLabel, width: Size.editorPrStatusLabel),
      Fonts.editorPrStatusLabel, Ink.editorMuted)
    let list = buttons()
    let buttonsWidth = list.reduce(0) { $0 + gap + Strip.buttonWidth($1.title, trailing: false) }
    let valueRight = min(right, valueLeft + Size.editorPrStatusValue)
    var value = Strip(top: y, height: height, right: valueRight, x: valueLeft)
    let valueEnd = valueLeft + Size.editorPrStatusValue
    let detailLeft = valueEnd + gap
    var detail = Strip(
      top: y, height: height, right: max(detailLeft, right - buttonsWidth), x: detailLeft)
    content(&value, &detail)
    elements += head.elements + value.elements + detail.elements
    var tail = Strip(top: y, height: height, right: right, x: max(valueEnd, right - buttonsWidth))
    for button in list {
      tail.gap(gap)
      tail.button(
        button.control, button.title, trailing: nil, filled: button.filled,
        lit: hovered == button.control)
    }
    elements += tail.elements
    y += height
  }

  /// 行の間の線（`.str+.str`）。
  mutating func line() {
    elements.append(
      .box(
        ZoneBox(
          frame: CGRect(x: 0, y: y, width: width, height: Theme.Stroke.hairline),
          fill: Ink.editorPrStatusLine)))
    y += Theme.Stroke.hairline
  }

  /// 状態の表の値（`.stv`。semibold・印 13 と間 7）。
  static func value(_ text: String, glyph: NSImage?, color: NSColor, _ strip: inout Strip) {
    if let glyph {
      strip.glyph(glyph, size: Size.editorPrStatusGlyph)
      strip.gap(Size.editorPrStatusValueGap)
    }
    strip.text(text, Fonts.editorPrStatusValue, color)
  }

  /// 一度も取得できずに失敗した値。
  static func unavailable(_ l10n: LocalizationStore, _ strip: inout Strip) {
    value(l10n.string(.editorPrResultsUnavailable), glyph: nil, color: Ink.editorMuted, &strip)
  }

  /// レビューの行: 全体の判定と、承認か修正依頼をした人ごとの札（入らない札は置かない）と「ほか N 人」。
  static func review(
    _ results: GitHubPullRequestResults, _ l10n: LocalizationStore, value strip: inout Strip,
    detail: inout Strip
  ) {
    switch results.decision {
    case .approved:
      value(
        l10n.string(.editorPrApproved),
        glyph: PrOverviewGlyphs.status(EditorGlyphs.checkedOut, "approved", Ink.success),
        color: Ink.success, &strip)
    case .changesRequested:
      value(
        l10n.string(.editorPrChangesRequested),
        glyph: PrOverviewGlyphs.status(
          EditorGlyphs.changesRequestedStatus, "changesRequested", Ink.editorWaiting),
        color: Ink.editorWaiting, &strip)
    case .reviewRequired:
      value(l10n.string(.editorPrReviewRequired), glyph: nil, color: Ink.editorMuted, &strip)
    case nil:
      value(l10n.string(.editorPrNoReviews), glyph: nil, color: Ink.editorMuted, &strip)
    }
    for (index, opinion) in results.opinions.enumerated() {
      if index > 0 { detail.gap(Size.editorPrStatusDetailGap) }
      reviewer(opinion, l10n, &detail)
    }
    if results.unreadOpinions > 0 {
      detail.gap(Size.editorPrStatusDetailGap)
      detail.text(
        l10n.format(.editorPrMoreReviewers, results.unreadOpinions), Fonts.editorPrStatusRow,
        Ink.editorMuted)
    }
  }

  /// レビュアーの札（`.rc`。高さ 22・左 3 右 10・丸・地 ink .07・primary・間 6）: 頭文字の丸と名前と状態（sans 11.5。承認は
  /// success、修正依頼は editorWaiting）。
  private static func reviewer(
    _ opinion: GitHubPullRequestResults.Opinion, _ l10n: LocalizationStore, _ strip: inout Strip
  ) {
    let approved = opinion.verdict == .approved
    let state = l10n.string(approved ? .editorPrApproved : .editorPrChangesRequested)
    let nameFont = Fonts.editorPrStatusRow
    let stateFont = Fonts.editorPrReviewerState
    let gap = Size.editorPrReviewerChipGap
    let avatar = Size.editorPrAvatar
    let width =
      Size.editorPrReviewerChipPadLeading + avatar + gap
      + PrCommentStyle.width(opinion.author, nameFont)
      + gap + PrCommentStyle.width(state, stateFont) + Size.editorPrReviewerChipPadTrailing
    let chipHeight = Size.editorPrReviewerChip
    let start = strip.x
    guard strip.take(width) != nil else { return }
    strip.elements.append(
      .box(
        ZoneBox(
          frame: CGRect(x: start, y: strip.mid - chipHeight / 2, width: width, height: chipHeight),
          radius: .init(chipHeight / 2),
          fill: Ink.surfaceInk.withAlphaComponent(Theme.Opacity.editorPrReviewerChip))))
    var inner = Strip(
      top: strip.top, height: strip.height, right: start + width,
      x: start + Size.editorPrReviewerChipPadLeading)
    inner.avatar(opinion.author)
    inner.gap(gap)
    inner.text(opinion.author, nameFont, Ink.textPrimary)
    inner.gap(gap)
    inner.text(state, stateFont, approved ? Ink.success : Ink.editorWaiting)
    strip.elements += inner.elements
  }

  /// チェックの行: いちばん重い様子（失敗 ＞ 実行中 ＞ 成功 ＞ スキップ）の数を値に出す。詳細には、ほかの様子の数を出す。失敗が在れば、さらに最初の失敗したチェックの名前
  /// （medium・primary）・「所要時間 · ワークフローの名前」・「ほか N 件」を出す。
  static func checks(
    _ results: GitHubPullRequestResults, _ l10n: LocalizationStore, value strip: inout Strip,
    detail: inout Strip
  ) {
    let counts = results.checkCounts
    switch counts.headline {
    case .some(let state):
      let key: L10nKey =
        switch state {
        case .failed: .editorPrChecksFailed
        case .running: .editorPrChecksRunning
        case .succeeded: .editorPrChecksSucceeded
        case .skipped: .editorPrChecksSkipped
        }
      value(
        l10n.format(key, counts[state]), glyph: state == .skipped ? nil : PrCheckText.image(state),
        color: PrCheckText.color(state), &strip)
    case nil:
      value(l10n.string(.editorPrNoChecks), glyph: nil, color: Ink.editorMuted, &strip)
    }
    let gap = Size.editorPrStatusDetailGap
    let font = Fonts.editorPrStatusRow
    let others = PrCheckText.counts(counts, except: counts.headline, l10n)
    if !others.isEmpty { detail.text(others, font, Ink.textSecondary) }
    guard counts.headline == .failed,
      let failed = results.checks.first(where: { $0.state == .failed })
    else { return }
    if !others.isEmpty {
      detail.gap(gap)
      detail.text("·", font, Ink.editorMuted)
      detail.gap(gap)
    }
    name(failed, l10n, &detail)
    if counts[.failed] > 1 {
      detail.gap(gap)
      detail.text("·", font, Ink.editorMuted)
      detail.gap(gap)
      detail.text(l10n.format(.editorPrMoreChecks, counts[.failed] - 1), font, Ink.editorMuted)
    }
  }

  /// チェックの名前（medium・primary）と、弱い字の「所要時間 · ワークフローの名前」（どちらも無ければ出さない）。
  static func name(
    _ check: GitHubPullRequestResults.Check, _ l10n: LocalizationStore, _ strip: inout Strip
  ) {
    strip.text(check.name, Fonts.editorPrStatusStrong, Ink.textPrimary)
    let meta = PrCheckText.meta(check, l10n.language)
    if !meta.isEmpty {
      strip.gap(Size.editorPrStatusDetailGap)
      strip.text(meta, Fonts.editorPrStatusRow, Ink.editorMuted)
    }
  }

  /// チェックの行の右端のボタン: 「ログを表示」（失敗したチェックの URL が http・https・mailto のときだけ。地つき）と「すべて
  /// 表示」「折りたたむ」（チェックが在るときだけ）。
  static func checkButtons(
    _ results: GitHubPullRequestResults, open: Bool, _ l10n: LocalizationStore
  ) -> [Button] {
    let counts = results.checkCounts
    var buttons: [Button] = []
    if counts.headline == .failed,
      let url = results.checks.first(where: { $0.state == .failed })?.url.flatMap({
        UntrustedLink($0, localHosts: []).webURL
      })
    {
      buttons.append(Button(control: .log(url), title: l10n.string(.editorPrViewLog), filled: true))
    }
    if counts.total > 0 {
      buttons.append(
        Button(
          control: .checks,
          title: l10n.string(open ? .editorPrCollapseChecks : .editorPrShowAllChecks),
          filled: false))
    }
    return buttons
  }

  /// 「すべて表示」で開くチェックの一覧（行の高さ 32。値の列に揃える）: 行ごとに、様子の印・名前・「所要時間 · ワークフローの
  /// 名前」・右端に「ログを表示」（URL が http・https・mailto のときだけ）。並びは失敗 → 実行中 → 成功 → スキップ。取得
  /// 件数の上限を超えてチェックが残っていれば、最後に「ほか N 件」（押すと GitHub のチェックのページ）。
  mutating func checkList(_ results: GitHubPullRequestResults) {
    let height = Size.editorPrCheckRow
    let gap = Size.editorPrStatusDetailGap
    for (index, check) in PrCheckText.ordered(results.checks).enumerated() {
      let url = check.url.flatMap { UntrustedLink($0, localHosts: []).webURL }
      let title = l10n.string(.editorPrViewLog)
      let buttonWidth = url == nil ? 0 : gap + Strip.buttonWidth(title, trailing: false)
      var strip = Strip(
        top: y, height: height, right: max(valueLeft, right - buttonWidth), x: valueLeft)
      strip.glyph(PrCheckText.image(check.state), size: Size.editorPrStatusGlyph)
      strip.gap(gap)
      Self.name(check, l10n, &strip)
      elements += strip.elements
      if let url {
        var tail = Strip(
          top: y, height: height, right: right, x: max(valueLeft, right - buttonWidth + gap))
        tail.button(
          .checkLog(index, url), title, trailing: nil, filled: false,
          lit: hovered == .checkLog(index, url))
        elements += tail.elements
      }
      y += height
    }
    if results.unreadChecks > 0 {
      var strip = Strip(top: y, height: height, right: right, x: valueLeft)
      strip.button(
        .moreChecks, l10n.format(.editorPrMoreChecks, results.unreadChecks), trailing: nil,
        filled: false, lit: hovered == .moreChecks)
      elements += strip.elements
      y += height
    }
  }
}
