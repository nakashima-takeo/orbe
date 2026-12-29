import AppKit
import SwiftUI

struct EditorBarRoot: View {
  let shell: EditorShellModel
  let sidebar: EditorSidebarState
  let itemList: EditorItemList
  let scm: ScmPanel
  let commitPopup: ScmCommitPopup
  let pullRequest: BranchPullRequest
  let pullRequestPanel: PrPanel
  let reviewPopup: PrReviewPopup
  let findField: EditorFindField
  let localization: LocalizationStore
  let fontResolver: ChromeFontResolver
  static let spacing: CGFloat = 6
  static let space = "editorBar"

  var body: some View {
    EditorBarRow {
      EditorSidebarToggle(isOpen: sidebar.isOpen, action: shell.toggleSidebar)
      EditorScreenSwitch(
        selection: shell.panel.screen, changesCount: scm.count,
        pullRequestNumber: pullRequest.state?.key.id.number,
        pullRequestFailing: shell.panel.screen == .pullRequest
          && (pullRequest.state?.results?.checkCounts[.failed] ?? 0) > 0,
        select: shell.selectScreen
      )
      .fixedSize()
      if let item = shell.currentItem { currentItem(item) }
      middle
      EditorPeekHint(isPeeking: shell.isPeeking, underlayKind: shell.underlayKind)
        .editorBarPart(.trailing, drops: .hint)
      trailing
    }
    .environment(\.editorBarActionFrame, shell.actionButtonFrameDidChange)
    .environment(\.localization, localization)
    .environment(\.chromeFontResolver, fontResolver)
  }

  @ViewBuilder private var middle: some View {
    switch shell.panel.screen {
    case .changes: changesMiddle
    case .pullRequest: pullRequestMiddle
    case .files: filesMiddle
    }
  }

  @ViewBuilder private var trailing: some View {
    switch shell.panel.screen {
    case .changes: changesTrailing
    case .pullRequest: pullRequestTrailing
    case .files: filesTrailing
    }
  }

  @ViewBuilder
  private func currentItem(_ item: EditorShellModel.CurrentItem) -> some View {
    switch item {
    case .file(let file):
      itemButton(help: .editorBarOpenFiles) { EditorCurrentFileLabel(file: file) }
      if file.isPreview {
        EditorTag(text: localization.string(.editorOpenFilesPreview))
          .editorBarPart(drops: .chip)
        EditorTextButton(
          title: localization.string(.editorOpenFilesKeepOpen),
          key: file.showsKeepOpenKey ? .glyph(EditorGlyphs.returnKey) : nil, style: .filled,
          action: shell.keepOpen)
      }
    case .diff(let subject):
      itemButton(help: .editorBarChangedFiles) {
        if case .commit(let commit) = subject.key.kind {
          EditorCurrentCommitDiffLabel(
            shortSha: commit.shortSha, name: DiffFileHeader.fileName(of: subject.key.path))
        } else {
          EditorCurrentDiffLabel(header: subject.header(scm: scm))
        }
      }
    case .list(let list):
      itemButton(help: .editorBarChangedFiles) {
        EditorReadableName(listTitle(list)) { title in
          Text(title)
            .font(Font.theme.editorItemButtonName)
            .foregroundStyle(Color.theme.textPrimary)
        }
      }
    }
  }

  private func listTitle(_ list: DiffListID) -> String {
    switch list {
    case .allChanges: localization.string(.editorScmAllChanges)
    case .section(.staged): localization.string(.editorScmListTitleStaged)
    case .section(.changes): localization.string(.editorScmListTitleChanges)
    case .pullRequestOverview: localization.string(.editorPrOverviewAllChanges)
    case .commit(let oid, _):
      localization.format(.editorCommitListTitle, String(oid.prefix(7)))
    }
  }

  private func itemButton<Label: View>(
    help: L10nKey, @ViewBuilder label: @escaping () -> Label
  ) -> some View {
    HStack(spacing: Self.spacing) {
      EditorBarSeparator()
      EditorItemButton(
        isOpen: itemList.isOpen, isEnabled: shell.canOpenItemList, help: localization.string(help),
        action: shell.toggleItemList, label: label
      )
      .onGeometryChange(for: CGRect.self) {
        $0.frame(in: .named(Self.space))
      } action: {
        shell.itemButtonFrameDidChange($0)
      }
    }
    .editorBarPart(grows: .itemWide)
  }
}

struct EditorBarRow<Content: View>: View {
  @ViewBuilder let content: () -> Content
  @Environment(\.colorScheme) private var scheme

  private let hairlineAlpha = 0.07

  var body: some View {
    VStack(spacing: 0) {
      EditorBarLayout(spacing: EditorBarRoot.spacing) { content() }
        .coordinateSpace(.named(EditorBarLayout.space))
        .clipped()
        .padding(.leading, 8)
        .padding(.trailing, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: Theme.Layout.editorBar - Theme.Stroke.hairline)
      Rectangle().fill(EditorInk(scheme).hairline(hairlineAlpha))
        .frame(height: Theme.Stroke.hairline)
    }
    .coordinateSpace(.named(EditorBarRoot.space))
  }
}

struct EditorSidebarToggle: View {
  let isOpen: Bool
  let action: () -> Void
  @Environment(\.localization) private var l10n

  var body: some View {
    EditorBarIconButton(
      glyph: EditorGlyphs.sidebarToggle, isPressed: isOpen,
      help: l10n.string(isOpen ? .editorBarHideSidebar : .editorBarShowSidebar), action: action)
  }
}

struct EditorScreenSwitch: View {
  let selection: EditorScreen
  let changesCount: Int
  let pullRequestNumber: Int?
  var pullRequestFailing = false
  let select: (EditorScreen) -> Void
  @Environment(\.localization) private var l10n

  private static let countLimit = 999
  private static let edgeAlpha = 0.05

  var body: some View {
    HStack(spacing: 2) {
      item(.changes, .editorScreenChanges, count: countText)
      item(
        .pullRequest, .editorScreenPullRequest, count: pullRequestNumber.map { "#\($0)" },
        failing: pullRequestFailing)
      item(.files, .editorScreenFiles, count: nil)
    }
    .padding(2)
    .background(
      RoundedRectangle(cornerRadius: 9)
        .fill(
          Color.theme.editorBarGroove.shadow(
            .inner(color: Color.theme.editorBarInset, radius: 1, y: 1)))
    )
    .overlay(
      RoundedRectangle(cornerRadius: 9)
        .strokeBorder(
          Color.theme.surfaceInk.opacity(Self.edgeAlpha), lineWidth: Theme.Stroke.hairline)
    )
  }

  private var countText: String? {
    guard changesCount > 0 else { return nil }
    return changesCount > Self.countLimit ? "\(Self.countLimit)+" : "\(changesCount)"
  }

  private func item(
    _ screen: EditorScreen, _ label: L10nKey, count: String?, failing: Bool = false
  ) -> some View {
    EditorScreenItem(
      label: l10n.string(label), count: count,
      failure: failing ? l10n.string(.editorPrChecksFailing) : nil, isSelected: selection == screen
    ) { select(screen) }
  }
}

private struct EditorScreenItem: View {
  let label: String
  let count: String?
  let failure: String?
  let isSelected: Bool
  let action: () -> Void

  private static let selectedAlpha = 0.11
  private static let highlightAlpha = 0.1

  var body: some View {
    HStack(spacing: 6) {
      Text(label)
        .font(Font.theme.editorBarSwitch)
        .foregroundStyle(isSelected ? Color.theme.textPrimary : Color.theme.textSecondary)
      if let count {
        Text(count)
          .font(Font.theme.editorBarCount)
          .foregroundStyle(isSelected ? Color.theme.accentBright : Color.theme.editorMuted)
      }
      if failure != nil {
        Circle().fill(Color.theme.danger)
          .frame(width: Theme.Layout.editorBarFailureDot, height: Theme.Layout.editorBarFailureDot)
      }
    }
    .lineLimit(1)
    .fixedSize()
    .padding(.horizontal, 11)
    .frame(height: 24)
    .background {
      if isSelected {
        RoundedRectangle(cornerRadius: 7)
          .fill(
            Color.theme.surfaceInk.opacity(Self.selectedAlpha)
              .shadow(
                .inner(color: Color.theme.surfaceInk.opacity(Self.highlightAlpha), radius: 0, y: 1)
              )
              .shadow(.drop(color: Color.theme.editorBarInset, radius: 1, y: 1))
          )
      }
    }
    .contentShape(Rectangle())
    .onTapGesture(perform: action)
    .accessibilityElement(children: .combine)
    .accessibilityLabel([label, count, failure].compactMap { $0 }.joined(separator: " "))
  }
}

struct EditorPeekHint: View {
  let isPeeking: Bool
  var underlayKind: EditorUnderlayKind = .terminal
  @Environment(\.localization) private var l10n

  var labelKey: L10nKey {
    switch underlayKind {
    case .terminal: .editorBarShowTerminal
    case .harness: .editorBarShowHarness
    }
  }

  var body: some View {
    HStack(spacing: 7) {
      if isPeeking {
        EditorKeyCap(
          content: .glyph(EditorGlyphs.optionKey), foreground: Color.theme.onAccent,
          ground: Color.theme.accentPrimary)
      } else {
        EditorKeyCap(content: .glyph(EditorGlyphs.optionKey))
      }
      Text(l10n.string(labelKey))
        .font(Font.theme.editorBarHint)
        .foregroundStyle(isPeeking ? Color.theme.textPrimary : Color.theme.editorMuted)
        .lineLimit(1)
    }
    .fixedSize()
  }
}

final class EditorBarHost: EditorMenuHost<EditorBarRoot> {
  override var acceptsFirstResponder: Bool { false }
}

final class EditorBelowBar: NSView {
  override var isFlipped: Bool { true }
}
