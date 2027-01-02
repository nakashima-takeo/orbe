import AppKit
import SwiftUI

struct PrPanelView: View {
  let panel: PrPanel
  let list: RowList<PrListSource>
  let commitList: RowList<CommitListSource>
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
    RowListHost(
      list: list, rowsVersion: panel.rowsVersion, selection: panel.selection,
      emoji: fontResolver.emojiFont, wantsFocus: panel.filesFocusRequest
    )
    .onChange(of: l10n.language, initial: true) { _, language in
      guard list.list.source.language != language else { return }
      list.list.source.language = language
      list.list.reloadRows()
    }
  }

  private var commits: some View {
    CommitListHost(list: commitList, model: panel.commitTree)
  }
}

private struct PrPanelTabs: View {
  let panel: PrPanel
  let content: GitHubPullRequestContent
  @Environment(\.localization) private var l10n

  var body: some View {
    EditorSidebarTabs(
      items: [
        .init(tab: .files, title: l10n.string(.editorPrFiles), count: content.files.count),
        .init(tab: .commits, title: l10n.string(.editorPrCommits), count: content.commitCount),
      ], selected: panel.tab, select: panel.onSelectTab
    ) { EmptyView() }
  }
}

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

enum PrPanelText {
  static func unavailable(_ reason: BranchPullRequest.Unavailable, _ l10n: LocalizationStore)
    -> String
  {
    switch reason {
    case .notGit: l10n.string(.editorScmNotManaged)
    case .repositoryFailed(let failure): failure.text(l10n)
    case .detached: l10n.string(.editorPrNotDetached)
    case .defaultBranch: l10n.string(.editorPrNotDefaultBranch)
    case .ghMissing: l10n.string(.editorPrGhMissing)
    case .ghUnauthed: l10n.string(.editorPrGhUnauthed)
    case .notGitHub: l10n.string(.editorPrNotGitHub)
    case .unverified: l10n.string(.editorPrUnverified)
    case .failed(let failure): text(failure, empty: .editorPrFailedRead, l10n.language)
    }
  }

  @MainActor
  static func failure(of panel: PrPanel, _ state: PullRequestState, _ l10n: LocalizationStore)
    -> String?
  {
    if let failure = state.contentFailure { return contentFailure(failure, l10n) }
    return panel.pullRequest.lookupFailure.map { unavailable($0, l10n) }
  }

  static func contentFailure(_ failure: GitHubFailure, _ l10n: LocalizationStore) -> String {
    text(failure, empty: .editorPrFailedRead, l10n.language)
  }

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

  static func reviewReadFailure(_ failure: GitHubFailure, _ l10n: LocalizationStore) -> String {
    l10n.format(.editorPrReviewReadFailed, text(failure, empty: .editorPrFailedRead, l10n.language))
  }

  @MainActor
  static func place(_ path: String, _ lines: GitHubLineRange?) -> String {
    let name = (path as NSString).lastPathComponent
    guard let lines else { return name }
    guard lines.start != nil else { return "\(name):\(lines.end.line)" }
    let (start, end) = PrCommentPicture.lineNumbers(lines)
    return "\(name):\(start)-\(end)"
  }

  static func resultsReadFailure(_ failure: GitHubFailure, _ l10n: LocalizationStore) -> String {
    l10n.format(
      .editorPrResultsReadFailed, text(failure, empty: .editorPrFailedRead, l10n.language))
  }

  static func writeFailure(_ failure: GitHubFailure, _ language: Language) -> String {
    if failure == .timedOut { return L10n.string(.editorPrWriteTimedOut, language) }
    return text(failure, empty: .editorPrFailedWrite, language)
  }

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
