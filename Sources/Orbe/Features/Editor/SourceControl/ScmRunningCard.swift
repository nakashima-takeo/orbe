import SwiftUI

struct ScmRunningCard: View {
  let kind: SourceControl.Kind
  let progress: String?
  let stop: () -> Void
  @Environment(\.localization) private var l10n

  var body: some View {
    EditorCardGround {
      HStack(spacing: Theme.Layout.editorRunningGap) {
        Text(l10n.string(kind.runningLabel))
          .font(Font.theme.editorDockCard)
          .foregroundStyle(Color.theme.textPrimary)
          .fixedSize()
        if let progress {
          Text(progress)
            .font(Font.theme.editorRunningProgress)
            .foregroundStyle(Color.theme.editorMuted)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: Theme.Layout.editorRunningProgressWidth, alignment: .leading)
        }
        EditorTextButton(title: l10n.string(.editorScmStop), style: .filled, action: stop)
      }
      .padding(.leading, Theme.Layout.editorRunningPadLeading)
      .padding(.trailing, Theme.Layout.editorRunningPadTrailing)
    }
    .overlay(alignment: .top) {
      EditorProgressLine()
        .padding(.horizontal, Theme.Layout.editorCardRadius)
        .allowsHitTesting(false)
    }
  }
}

extension SourceControl.Kind {
  var runningLabel: L10nKey {
    switch self {
    case .stage: .editorScmRunningStage
    case .unstage: .editorScmRunningUnstage
    case .discard: .editorScmRunningDiscard
    case .commit: .editorScmRunningCommit
    case .amend: .editorScmRunningAmend
    case .undo: .editorScmRunningUndo
    case .pull: .editorScmRunningPull
    case .push: .editorScmRunningPush
    case .fetch: .editorScmRunningFetch
    case .sync: .editorScmRunningSync
    case .publish: .editorScmRunningPublish
    case .commitAndPush: .editorScmRunningCommitAndPush
    }
  }
}
