import AppKit
import SwiftUI

/// 左の列: PR のパネル（デザインの見本の `.tree`）。PR があって中身が読めていれば、上から切り替え（「変更ファイル N」
/// 「コミット N」）、変更ファイルなら絞り込みの行・進み具合・変更ファイルの列（「概要」の行とツリー。AppKit）、コミットなら
/// コミットの列（AppKit）。PR が無い・表示できない・中身の最初の読みが失敗したときは短い一言だけ（見出しと理由、作成と
/// 再読込のボタンは本体が出す）。根が変わると面はパネルと列を組で作り直すので、中身はパネルで同一視する。
struct PrPanelView: View {
  let panel: PrPanel
  let list: RowList<PrListSource>
  let commitList: RowList<PrCommitListSource>
  /// フォーカスを本体の行き先へ移す（空の絞り込みの欄の esc）。
  let focusBody: () -> Void
  @Environment(\.chromeFontResolver) private var fontResolver
  @Environment(\.localization) private var l10n

  var body: some View {
    EditorSidebarPanel {
      content
    }
    .id(ObjectIdentifier(panel))
    .onDisappear(perform: panel.panelDidHide)
  }

  @ViewBuilder private var content: some View {
    switch panel.pullRequest.answer {
    case .reading: EmptyView()
    case .unavailable: EditorSidebarNote(text: l10n.string(.editorUnavailable))
    case .noPullRequest: EditorSidebarNote(text: l10n.string(.editorPrNone))
    case .pullRequest(let state):
      if let content = state.content {
        PrPanelTabs(panel: panel, content: content)
        switch panel.tab {
        case .files: files(state)
        case .commits: commits
        }
      } else if PrPanelText.failure(of: panel, state, l10n) != nil {
        EditorSidebarNote(text: l10n.string(.editorUnavailable))
      }
    }
  }

  @ViewBuilder private func files(_ state: PullRequestState) -> some View {
    PrFilterRow(panel: panel, focusBody: focusBody)
    PrProgress(state: state)
    if panel.matchesNothing {
      Text(l10n.string(.editorFilterNoMatches))
        .font(Font.theme.editorSearchNote)
        .foregroundStyle(Color.theme.editorTertiary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Theme.Space.beat)
        .padding(.bottom, Theme.Space.step)
    }
    PrListHost(
      list: list, rowsVersion: panel.rowsVersion, selection: panel.selection,
      emoji: fontResolver.emojiFont, wantsFocus: panel.focusRequest
    )
    .onChange(of: l10n.language, initial: true) { _, language in
      guard list.list.source.language != language else { return }
      list.list.source.language = language
      list.list.reloadRows()
    }
  }

  /// コミットの列。相対の時刻は、出している間だけ 1 分ごとに描き直す。
  private var commits: some View {
    TimelineView(.everyMinute) { timeline in
      PrCommitListHost(
        list: commitList, version: panel.commitsVersion, now: timeline.date,
        emoji: fontResolver.emojiFont)
    }
    .onChange(of: l10n.language, initial: true) { _, language in
      guard commitList.list.source.language != language else { return }
      commitList.list.source.language = language
      commitList.list.reloadRows()
    }
  }
}

/// 切り替え（padding 8 8 6・間 2）: 「変更ファイル N」「コミット N」。ボタンは高さ 24・左右 9・角丸 6・sans 12.5 medium と
/// 数 mono 10.5。出している側は地 editorListSelection・字 primary、ほかは字 muted。
private struct PrPanelTabs: View {
  let panel: PrPanel
  let content: GitHubPullRequestContent
  @Environment(\.localization) private var l10n

  var body: some View {
    HStack(spacing: 2) {
      tab(.files, title: l10n.string(.editorPrFiles), count: content.files.count)
      tab(.commits, title: l10n.string(.editorPrCommits), count: content.commitCount)
      Spacer(minLength: 0)
    }
    .padding(.top, 8)
    .padding(.horizontal, 8)
    .padding(.bottom, 6)
  }

  private func tab(_ tab: PrPanel.Tab, title: String, count: Int) -> some View {
    let isOn = panel.tab == tab
    return PrPanelTab(title: title, count: count, isOn: isOn) { panel.show(tab) }
  }
}

private struct PrPanelTab: View {
  let title: String
  let count: Int
  let isOn: Bool
  let action: () -> Void
  @State private var hovering = false

  var body: some View {
    HStack(spacing: 6) {
      Text(title).font(Font.theme.editorPrTab)
      Text(count.formatted()).font(Font.theme.editorPrTabCount)
    }
    .lineLimit(1)
    .fixedSize()
    .foregroundStyle(
      isOn
        ? Color.theme.textPrimary : hovering ? Color.theme.textSecondary : Color.theme.editorMuted
    )
    .padding(.horizontal, Theme.Layout.editorPrTabPadX)
    .frame(height: Theme.Layout.editorPrTab)
    .background(
      RoundedRectangle(cornerRadius: Theme.Layout.editorPrTabRadius)
        .fill(isOn ? Color.theme.editorListSelection : .clear)
    )
    .contentShape(Rectangle())
    .onHover { hovering = $0 }
    .onTapGesture(perform: action)
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
  }
}

/// 絞り込みの行（padding 0 8 8・間 2）: 欄（高さ 26。右 4）と、押している間だけ効く 3 つのボタン（未確認だけ・コメントの
/// あるだけ・リスト表示）。欄はエクスプローラーの絞り込みの欄と同じ決まり——枠のどこを押しても焦点が入る・esc は字が在れば
/// 消し、空なら本体へ・変換中の字は確定まで入らない・↵ と ⇥ は何もしない。焦点の出入りはパネルへ写す。
private struct PrFilterRow: View {
  let panel: PrPanel
  let focusBody: () -> Void
  @Environment(\.localization) private var l10n

  var body: some View {
    HStack(spacing: 2) {
      EditorFieldFrame(
        height: Theme.Layout.editorPrFilterField, isFocused: panel.isFilterFocused
      ) {
        EditorTextField(
          text: panel.filter.text, placeholder: l10n.string(.editorFilterPlaceholder),
          font: Theme.Typography.editorTreeFilter, placeholderColor: Theme.Color.editorMuted,
          onTextChange: panel.setFilterText,
          onFocusChange: { panel.isFilterFocused = $0 },
          onEscape: { _ in
            if panel.filter.text.isEmpty {
              focusBody()
            } else {
              panel.setFilterText("")
            }
          })
      }
      .padding(.trailing, 4)
      PrFilterToggle(
        glyph: EditorGlyphs.eye, help: l10n.string(.editorPrUnviewedOnly),
        isOn: panel.filter.unviewedOnly, action: panel.toggleUnviewedOnly)
      PrFilterToggle(
        glyph: EditorGlyphs.comment, help: l10n.string(.editorPrCommentedOnly),
        isOn: panel.filter.commentedOnly, action: panel.toggleCommentedOnly)
      PrFilterToggle(
        glyph: EditorGlyphs.viewAsList, help: l10n.string(.editorPrListView),
        isOn: !panel.asTree, action: panel.toggleViewAsTree)
    }
    .padding(.horizontal, 8)
    .padding(.bottom, 8)
  }
}

/// 押している間だけ効くボタン（24 角・角丸 6・印 14）。素の姿は字 muted、押している間とホバーは地 ink .08・字 primary。
private struct PrFilterToggle: View {
  let glyph: EditorGlyphs.Glyph
  let help: String
  let isOn: Bool
  let action: () -> Void
  @State private var hovering = false
  @Environment(\.colorScheme) private var scheme

  private static let fillAlpha = 0.08

  var body: some View {
    let lit = isOn || hovering
    EditorGlyphView(
      glyph: glyph, size: Theme.Layout.editorPrRowGlyph,
      color: lit ? Color.theme.textPrimary : Color.theme.editorMuted
    )
    .frame(width: Theme.Layout.editorPrFilterButton, height: Theme.Layout.editorPrFilterButton)
    .background(
      RoundedRectangle(cornerRadius: Theme.Layout.editorPrFilterButtonRadius)
        .fill(lit ? EditorInk(scheme).fill(Self.fillAlpha) : .clear)
    )
    .contentShape(Rectangle())
    .onHover { hovering = $0 }
    .onTapGesture(perform: action)
    .help(help)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(help)
    .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
  }
}

/// 進み具合（padding 0 12 10・間 10）: 「M/N 確認済み」（mono 10.5 secondary）と棒（高さ 3・角丸 2。地 ink .1、確認済みの
/// 割合を accent）。数は絞り込みに依らない。
private struct PrProgress: View {
  let state: PullRequestState
  @Environment(\.colorScheme) private var scheme
  @Environment(\.localization) private var l10n

  private static let groundAlpha = 0.1

  var body: some View {
    let count = state.viewedCount
    HStack(spacing: 10) {
      Text(l10n.format(.editorPrViewedCount, count.viewed, count.total))
        .font(Font.theme.editorPrProgress)
        .foregroundStyle(Color.theme.textSecondary)
        .lineLimit(1)
        .fixedSize()
      GeometryReader { geometry in
        let fraction = count.total > 0 ? CGFloat(count.viewed) / CGFloat(count.total) : 0
        ZStack(alignment: .leading) {
          Capsule().fill(Color.theme.surfaceInk.opacity(Self.groundAlpha))
          Capsule().fill(Color.theme.accentPrimary).frame(width: geometry.size.width * fraction)
        }
      }
      .frame(height: Theme.Layout.editorPrProgressBar)
    }
    .padding(.horizontal, 12)
    .padding(.bottom, 10)
  }
}

/// PR のパネルの変更ファイルの列を SwiftUI に載せる。
private struct PrListHost: NSViewRepresentable {
  let list: RowList<PrListSource>
  let rowsVersion: Int
  let selection: PrRowID?
  let emoji: NSFont?
  let wantsFocus: Bool

  func makeNSView(context: Context) -> RowList<PrListSource> { list }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: RowList<PrListSource>, context: Context)
    -> CGSize?
  {
    proposal.replacingUnspecifiedDimensions()
  }

  func updateNSView(_ list: RowList<PrListSource>, context: Context) {
    list.update(
      rowsVersion: rowsVersion, selection: selection, emoji: emoji, wantsFocus: wantsFocus)
  }
}

/// PR のパネルのコミットの列を SwiftUI に載せる。版に今の分を混ぜ、1 分ごとに見えている行を描き直す。
private struct PrCommitListHost: NSViewRepresentable {
  let list: RowList<PrCommitListSource>
  let version: Int
  let now: Date
  let emoji: NSFont?

  func makeNSView(context: Context) -> RowList<PrCommitListSource> { list }

  func sizeThatFits(
    _ proposal: ProposedViewSize, nsView: RowList<PrCommitListSource>, context: Context
  ) -> CGSize? {
    proposal.replacingUnspecifiedDimensions()
  }

  func updateNSView(_ list: RowList<PrCommitListSource>, context: Context) {
    var hasher = Hasher()
    hasher.combine(version)
    hasher.combine(Int(now.timeIntervalSinceReferenceDate / 60))
    list.update(rowsVersion: hasher.finalize(), selection: nil, emoji: emoji, wantsFocus: false)
  }
}

/// PR のパネルの文言（理由・失敗・帯）。
enum PrPanelText {
  static func unavailable(_ reason: BranchPullRequest.Unavailable, _ l10n: LocalizationStore)
    -> String
  {
    switch reason {
    case .notGit: l10n.string(.editorScmNotManaged)
    case .detached: l10n.string(.editorPrNotDetached)
    case .defaultBranch: l10n.string(.editorPrNotDefaultBranch)
    case .ghMissing: l10n.string(.editorPrGhMissing)
    case .ghUnauthed: l10n.string(.editorPrGhUnauthed)
    case .notGitHub: l10n.string(.editorPrNotGitHub)
    case .unverified: l10n.string(.editorPrUnverified)
    case .failed(let failure): text(failure, empty: .editorPrFailedRead, l10n.language)
    }
  }

  /// PR の中身がまだ読めていない間の失敗の文——中身の読みの失敗か、PR を保ったまま今のブランチの PR を引き直せなかった理由
  /// （閉じた印に依らない）。
  @MainActor
  static func failure(of panel: PrPanel, _ state: PullRequestState, _ l10n: LocalizationStore)
    -> String?
  {
    if let failure = state.contentFailure { return contentFailure(failure, l10n) }
    return panel.pullRequest.lookupFailure.map { unavailable($0, l10n) }
  }

  /// PR の中身の読みの失敗の文。
  static func contentFailure(_ failure: GitHubFailure, _ l10n: LocalizationStore) -> String {
    text(failure, empty: .editorPrFailedRead, l10n.language)
  }

  /// 確認済みの書き込みの失敗の文。
  static func viewedFailure(_ failure: GitHubFailure, _ l10n: LocalizationStore) -> String {
    text(failure, empty: .editorPrFailedWrite, l10n.language)
  }

  static func drift(_ drift: BranchPullRequest.Drift, _ l10n: LocalizationStore) -> String {
    switch drift {
    case .inSync: return l10n.string(.editorPrInSync)
    case .differs: return l10n.string(.editorPrHeadDiffers)
    case .diverged(let ahead, let behind):
      var parts: [String] = []
      if ahead > 0 { parts.append(l10n.format(.editorPrUnpushed, ahead)) }
      if behind > 0 { parts.append(l10n.format(.editorPrUnfetched, behind)) }
      return parts.joined(separator: "・")
    }
  }

  /// レビューのやりとりの読みの失敗の文。
  static func reviewReadFailure(_ failure: GitHubFailure, _ l10n: LocalizationStore) -> String {
    l10n.format(.editorPrReviewReadFailed, text(failure, empty: .editorPrFailedRead, l10n.language))
  }

  /// スレッドの場所 `ファイル名:行`（範囲なら `ファイル名:始まりの行-終わりの行`。番号はスレッドの頭と同じ規則で、側をまたぐ
  /// 範囲だけ差分の記号 − ＋ を付ける。行を持たなければ `ファイル名`）。レビューのポップアップの場所の札と、概要の未解決の
  /// スレッドの行が使う。
  @MainActor
  static func place(_ path: String, _ lines: GitHubLineRange?) -> String {
    let name = (path as NSString).lastPathComponent
    guard let lines else { return name }
    guard lines.start != nil else { return "\(name):\(lines.end.line)" }
    let (start, end) = PrCommentPicture.lineNumbers(lines)
    return "\(name):\(start)-\(end)"
  }

  /// レビューとチェックの結果の読みの失敗の文。
  static func resultsReadFailure(_ failure: GitHubFailure, _ l10n: LocalizationStore) -> String {
    l10n.format(
      .editorPrResultsReadFailed, text(failure, empty: .editorPrFailedRead, l10n.language))
  }

  /// レビューへの書き込み（コメント・返信・解決・レビューの送信）の失敗の文。時間切れは、GitHub に届いていたかもしれないことを
  /// 告げる。
  static func writeFailure(_ failure: GitHubFailure, _ language: Language) -> String {
    if failure == .timedOut { return L10n.string(.editorPrWriteTimedOut, language) }
    return text(failure, empty: .editorPrFailedWrite, language)
  }

  /// gh の失敗の文。決まった文の種類はその文、それ以外は gh のエラー文の要点（空なら `empty`）。
  private static func text(_ failure: GitHubFailure, empty: L10nKey, _ language: Language)
    -> String
  {
    switch failure {
    case .unauthenticated: L10n.string(.editorPrFailedUnauthenticated, language)
    case .rateLimited: L10n.string(.editorPrFailedRateLimited, language)
    case .unreachable: L10n.string(.editorPrFailedUnreachable, language)
    case .timedOut: L10n.string(.editorPrFailedTimedOut, language)
    case .reason(let reason): reason.isEmpty ? L10n.string(empty, language) : reason
    }
  }
}
