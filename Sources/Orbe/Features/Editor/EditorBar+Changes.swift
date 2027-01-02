import SwiftUI

extension EditorBarRoot {
  @ViewBuilder var changesMiddle: some View {
    if scm.opening?.repo != nil {
      if let branch = ScmBranch(scm.branch) {
        HStack(spacing: Self.spacing) {
          EditorBarSeparator()
          ScmBranchChip(label: branch.label)
            .onBarChipFrameChange { shell.barChipFrameDidChange(.changes, $0) }
        }
        .editorBarPart(drops: .chip, grows: .chipWide)
      }
      if let sync = scm.syncState {
        ScmSyncButton(state: sync, sync: scm.sync, publish: scm.control.publish)
      }
    }
  }

  @ViewBuilder var changesTrailing: some View {
    if scm.opening?.repo != nil {
      ScmCommitButton(
        counts: commitPopup.panel.stagedLines?.counts, isOpen: commitPopup.isOpen,
        toggle: commitPopup.toggle)
    }
  }
}

struct ScmBranchChip: View {
  let label: String

  var body: some View {
    EditorBarChip(
      help: label,
      content: {
        EditorGlyphView(
          glyph: EditorGlyphs.branch, size: Theme.Layout.editorBranchGlyph,
          color: Color.theme.textPrimary)
        EditorReadableName(
          label, prefixLength: Theme.Layout.editorBarChipReadablePrefix, truncation: .tail
        ) { Text($0) }
      })
  }
}

struct ScmSyncButton: View {
  let state: ScmSyncState
  let sync: () -> Void
  let publish: () -> Void
  @Environment(\.localization) private var l10n

  var body: some View {
    EditorBarChip(
      style: .filled, isEnabled: state.isEnabled, help: help,
      action: {
        switch state.action {
        case .sync: sync()
        case .upstreamGone: break
        case .publish: publish()
        }
      },
      content: {
        switch state.action {
        case .sync(let divergence):
          Text(l10n.string(.editorScmSync))
          if let divergence { counts(divergence) }
        case .upstreamGone:
          Text(l10n.string(.editorScmSync))
        case .publish:
          Text(l10n.string(.editorScmPublish))
        }
      }
    )
    .fixedSize()
  }

  private var help: String {
    switch state.action {
    case .sync(let divergence?): l10n.string(.editorScmSync) + " " + divergence.arrows
    case .sync(nil): l10n.string(.editorScmSync)
    case .upstreamGone(let upstream): l10n.format(.editorScmSyncUpstreamGone, upstream)
    case .publish: l10n.string(.editorScmPublish)
    }
  }

  private func counts(_ divergence: GitStatus.Divergence) -> some View {
    HStack(spacing: Theme.Layout.editorBarChipFilledGap) {
      if divergence.ahead > 0 { count(EditorGlyphs.arrowUp, divergence.ahead) }
      if divergence.behind > 0 { count(EditorGlyphs.arrowDown, divergence.behind) }
    }
  }

  private func count(_ glyph: EditorGlyphs.Glyph, _ number: Int) -> some View {
    HStack(spacing: Theme.Layout.editorSyncArrowGap) {
      EditorGlyphView(
        glyph: glyph, size: Theme.Layout.editorBranchGlyph, color: Color.theme.textSecondary)
      Text("\(number)")
        .font(Font.theme.editorSyncCount)
        .foregroundStyle(Color.theme.textSecondary)
    }
  }
}

struct ScmCommitButton: View {
  let counts: GitLineCounts?
  let isOpen: Bool
  let toggle: () -> Void
  @Environment(\.localization) private var l10n

  var body: some View {
    EditorBarActionButton(
      title: l10n.string(.editorScmCommit), isOpen: isOpen,
      help: l10n.string(.editorScmCommit), accessibilityName: counts.map(accessibilityName),
      action: toggle,
      detail: {
        if let counts {
          HStack(spacing: Theme.Space.note) {
            Text(l10n.string(.editorScmStagedDetail))
              .font(Font.theme.editorItemListHint)
              .foregroundStyle(Color.theme.textSecondary)
            HStack(spacing: Theme.Space.note) {
              if counts.added > 0 {
                Text(Self.added(counts)).foregroundStyle(Color.theme.diffAdded)
              }
              if counts.deleted > 0 {
                Text(Self.deleted(counts)).foregroundStyle(Color.theme.diffRemoved)
              }
            }
            .font(Font.theme.editorBarCount)
          }
        }
      })
  }

  private static func added(_ counts: GitLineCounts) -> String { "+\(counts.added)" }
  private static func deleted(_ counts: GitLineCounts) -> String { "−\(counts.deleted)" }

  private func accessibilityName(_ counts: GitLineCounts) -> String {
    let numbers = [
      counts.added > 0 ? Self.added(counts) : nil, counts.deleted > 0 ? Self.deleted(counts) : nil,
    ].compactMap { $0 }
    return l10n.format(.editorScmCommitWithStaged, numbers.joined(separator: " "))
      .trimmingCharacters(in: .whitespaces)
  }
}
