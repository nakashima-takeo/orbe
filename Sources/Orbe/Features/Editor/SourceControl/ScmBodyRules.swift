/// Changes の本体の決まり——区分の中身と、本体がいま出している表示だけから答える（状態を持たない）。絞り込みは入力にしない。
enum ScmBodyRules {
  /// 既定の一覧——「変更」にファイルがあれば「変更」、無くて「ステージ済み」にあれば「ステージ済み」、どちらも無ければ nil。
  static func defaultList(_ changes: ScmChanges) -> DiffListID? {
    if !changes.changes.isEmpty { return .section(.changes) }
    if !changes.staged.isEmpty { return .section(.staged) }
    return nil
  }

  /// 一覧から入っていない個別 `key` の戻り先——`key` の種類に当たる区分に同じパスのファイルが在ればその区分、無ければ既定の
  /// 一覧。
  static func returnList(of key: EditorDiff.Key, in changes: ScmChanges) -> DiffListID? {
    if let section = ScmSection(key.kind), changes.file(in: section, path: key.path) != nil {
      return .section(section)
    }
    return defaultList(changes)
  }

  /// 区分を移ったファイルの追従の行き先——個別 `key` のファイルが、前の区分の中身では `key` の種類に当たる区分に在り、新しい
  /// 区分の中身ではその区分に無く、もう一方の区分に在れば、もう一方の区分の同じファイルの差分。それ以外は nil。
  static func follow(
    _ key: EditorDiff.Key, from previous: ScmChanges, to changes: ScmChanges
  ) -> EditorDiff.Key? {
    guard let section = ScmSection(key.kind),
      previous.file(in: section, path: key.path) != nil,
      changes.file(in: section, path: key.path) == nil,
      changes.file(in: section.other, path: key.path) != nil
    else { return nil }
    return EditorDiff.Key(root: key.root, path: key.path, kind: section.other.diffKind)
  }

  /// 個別 `key` に合う左の列の行（そのファイルの行。区分の中身に無ければ nil）。
  static func row(of key: EditorDiff.Key, in changes: ScmChanges) -> ScmRowID? {
    guard let section = ScmSection(key.kind), changes.file(in: section, path: key.path) != nil
    else { return nil }
    return ScmRowID(section: section, path: key.path)
  }

  /// 一覧 `id` に合う左の列の行（その区分の見出し）。
  static func row(of id: DiffListID) -> ScmRowID {
    switch id {
    case .section(let section): ScmRowID(section: section, path: nil)
    }
  }

  /// 一覧 `id` のファイルの列——その区分のファイルを、区分の中身の順に、区分に当たる種類の差分のキーにしたもの。
  static func files(of id: DiffListID, root: String, in changes: ScmChanges) -> [EditorDiff.Key] {
    switch id {
    case .section(let section):
      changes.files(in: section).map {
        EditorDiff.Key(root: root, path: $0.path, kind: section.diffKind)
      }
    }
  }
}
