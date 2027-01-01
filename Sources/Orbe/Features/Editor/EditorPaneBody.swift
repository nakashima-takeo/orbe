import OrbeEditorCore
import SwiftUI

struct EditorFaceRoot: View {
  let localization: LocalizationStore
  var screen = EditorEmptyView.Screen.files
  let scm: ScmPanel
  var underlayKind = EditorUnderlayKind.terminal
  var onPress: () -> Void = {}

  var body: some View {
    EditorEmptyView(screen: screen, scm: scm, underlayKind: underlayKind)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .contentShape(Rectangle())
      .onTapGesture(perform: onPress)
      .environment(\.localization, localization)
  }
}

enum EditorBody {
  case document(DocumentStack)
  case rendered(RenderedDocument)
  case diff(EditorDiffList)
  case pullRequestNotice
  case empty

  func isSame(as other: EditorBody) -> Bool {
    switch (self, other) {
    case (.document(let x), .document(let y)): x === y
    case (.rendered(let x), .rendered(let y)): x === y
    case (.diff(let x), .diff(let y)): x === y
    case (.pullRequestNotice, .pullRequestNotice), (.empty, .empty): true
    default: false
    }
  }
}
