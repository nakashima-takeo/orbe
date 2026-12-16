import SwiftUI

/// Files と Changes の本体が空のときの表示。出すものが無い・表示できないときは、中央に見出しと案内の一文と（あれば）
/// ショートカットの行を出し、出すものがまだ決まらない間（判定の前・読み込み中・diff が自動で開く前）は何も出さない。
/// Files は文書を開いていないとき、Changes は git 管理外・変更タブの変更なし・グラフタブのコミット 0 件で決まる（グラフを
/// 読めていない間は何も出さない）。
struct EditorEmptyView: View {
  /// 空になりうる画面（PR の画面の本体は、diff が無ければ概要）。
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
    if scm.isManaged == false {
      EditorMessage(
        title: l10n.string(.editorScmUnavailableTitle), lead: l10n.string(.editorScmNotManaged))
    } else if scm.tab == .graph {
      if scm.isManaged == true, scm.graph?.commits.isEmpty == true {
        EditorMessage(title: l10n.string(.editorScmNoCommits))
      }
    } else if scm.isManaged == true, scm.rowsVersion > 0, scm.count == 0 {
      EditorMessage(
        title: l10n.string(.editorScmNoChanges), lead: l10n.string(.editorScmNoChangesLead))
    }
  }
}

/// 本体の中央の見出し（sans 14 medium・textSecondary）と案内の一文（sans 12.5・editorMuted）、その下の部品（ボタンなら 12 下）。
/// 置き場は本体の下 60 を除いた範囲の中央（デザインの見本の `.emp`）。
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

/// ショートカットの行: 案内（sans 12.5・editorMuted）と、8 右にキーの札。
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

/// 左の列の一言（デザインの見本の `.te`。sans 12・editorMuted・中央・padding 22 14）。出すものが無い・表示できないときに
/// 出す。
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
    /// 文書を開いていない Files の本体を面の地（bgBase）の上で描く。gallery が dark / light を撮る。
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
