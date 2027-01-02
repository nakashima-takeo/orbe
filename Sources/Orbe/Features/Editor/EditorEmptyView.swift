import SwiftUI

struct EditorEmptyView: View {
  enum Screen: Equatable {
    case files
    case changes
  }

  let screen: Screen
  let scm: ScmPanel
  var underlayKind: EditorUnderlayKind = .terminal
  @Environment(\.localization) private var l10n

  var backLabelKey: L10nKey {
    switch underlayKind {
    case .terminal: .editorEmptyBackToTerminal
    case .harness: .editorEmptyBackToHarness
    }
  }

  var body: some View {
    switch screen {
    case .files: files
    case .changes: changes
    }
  }

  private var files: some View {
    EditorMessage(title: l10n.string(.editorEmptyLead)) {
      VStack(spacing: 6) {
        EditorShortcutRow(label: l10n.string(.editorEmptySearchProject), key: "⌘⇧F")
        EditorShortcutRow(label: l10n.string(backLabelKey), key: "⌘E")
      }
      .padding(.top, 8)
    }
  }

  @ViewBuilder private var changes: some View {
    switch scm.opening {
    case nil: EmptyView()
    case .opened: openedChanges
    case .outside:
      EditorMessage(
        title: l10n.string(.editorScmUnavailableTitle), lead: l10n.string(.editorScmNotManaged))
    case .failed(let failure):
      EditorMessage(
        title: l10n.string(.editorScmUnavailableTitle), lead: failure.text(l10n)
      ) {
        EditorLargeButton(title: l10n.string(.editorScmRefresh), action: scm.refresh)
          .padding(.top, 12)
      }
    }
  }

  @ViewBuilder private var openedChanges: some View {
    if scm.tab == .graph {
      if scm.graph?.commits.isEmpty == true {
        EditorMessage(title: l10n.string(.editorScmNoCommits))
      }
    } else if scm.rowsVersion > 0, scm.count == 0 {
      EditorMessage(
        title: l10n.string(.editorScmNoChanges), lead: l10n.string(.editorScmNoChangesLead))
    }
  }
}

struct EditorMessage<Extra: View>: View {
  let title: String
  var lead: String?
  @ViewBuilder var extra: Extra

  var body: some View {
    VStack(spacing: 6) {
      Text(title)
        .font(Font.theme.editorEmptyTitle)
        .foregroundStyle(Color.theme.textSecondary)
      if let lead {
        Text(lead)
          .font(Font.theme.editorEmptyText)
          .foregroundStyle(Color.theme.editorMuted)
      }
      extra
    }
    .multilineTextAlignment(.center)
    .fixedSize(horizontal: false, vertical: true)
    .padding(.horizontal, Theme.Space.bar)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .padding(.bottom, 60)
  }
}

extension EditorMessage where Extra == EmptyView {
  init(title: String, lead: String? = nil) {
    self.init(title: title, lead: lead) { EmptyView() }
  }
}

private struct EditorShortcutRow: View {
  let label: String
  let key: String

  var body: some View {
    HStack(spacing: 8) {
      Text(label)
        .font(Font.theme.editorEmptyText)
        .foregroundStyle(Color.theme.editorMuted)
      EditorKeyCap(content: .text(key))
    }
  }
}

struct EditorSidebarNote: View {
  let text: String

  var body: some View {
    Text(text)
      .font(Font.theme.editorSidebarNote)
      .foregroundStyle(Color.theme.editorMuted)
      .multilineTextAlignment(.center)
      .frame(maxWidth: .infinity)
      .padding(.horizontal, 14)
      .padding(.vertical, 22)
  }
}

#if DEBUG
  enum EditorEmptyFixtures {
    @MainActor static func gallery() -> some View {
      let root = FileManager.default.temporaryDirectory.path
      return EditorEmptyView(screen: .files, scm: ScmPanel(root: root))
        .background(Color.theme.bgBase)
        .environment(\.localization, LocalizationStore(language: .ja))
    }
  }

  #Preview("EditorEmptyView") {
    EditorEmptyFixtures.gallery().frame(width: 640, height: 480)
  }
#endif
