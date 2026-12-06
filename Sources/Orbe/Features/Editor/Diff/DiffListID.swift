/// 本体に出す一覧の識別。
enum DiffListID: Hashable {
  /// ソース管理のすべての変更の一覧。
  case allChanges
  /// ソース管理の区分の一覧。
  case section(ScmSection)

  /// 一覧を出す画面。
  var screen: EditorScreen {
    switch self {
    case .allChanges, .section: .changes
    }
  }
}
