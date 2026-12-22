/// Changes の本体の決まり——区分の中身・status の 1 ファイル・本体がいま出している表示だけから答える（状態を持たない）。絞り込みは入力にしない。
enum ScmBodyRules {
  /// 既定の一覧——変更のあるファイルがあれば「すべての変更」、無ければ nil。
  static func defaultList(_ changes: ScmChanges) -> DiffListID? {
    changes.all.isEmpty ? nil : .allChanges
  }

  /// 一覧 `id` を今出せるか——変更の総件数が 1 以上のときだけ（総件数 1 以上なら片方の区分だけ空でも出せる）。
  static func canShow(_ id: DiffListID, in changes: ScmChanges) -> Bool {
    switch id {
    case .allChanges, .section: !changes.all.isEmpty
    case .pullRequestOverview, .commit: false
    }
  }

  /// 一覧から入っていない個別 `key` の戻り先——`key` の種類に当たる区分に同じパスのファイルが在ればその区分、無ければ既定の
  /// 一覧。
  static func returnList(of key: EditorDiff.Key, in changes: ScmChanges) -> DiffListID? {
    if let section = ScmSection(key.kind), changes.file(in: section, path: key.path) != nil {
      return .section(section)
    }
    return defaultList(changes)
  }

  /// 一覧の区画 `key` のファイル名から入る個別のキー——「すべての変更」の区画は「変更」に在れば作業ツリー diff、無ければ
  /// ステージ済み diff。区分の区画はそのまま。
  static func singleKey(of key: EditorDiff.Key, in changes: ScmChanges) -> EditorDiff.Key {
    guard key.kind == .allChanges else { return key }
    let kind: EditorDiff.Kind =
      changes.file(in: .changes, path: key.path) != nil ? .workingTree : .staged
    return EditorDiff.Key(root: key.root, path: key.path, kind: kind)
  }

  /// status の 1 ファイル `entry` の個別の種類——作業ツリー側の変化か競合があれば作業ツリー diff、無ければステージ済み diff
  /// （どちらも無ければ nil）。
  static func singleKind(of entry: GitStatus.Entry) -> EditorDiff.Kind? {
    if entry.isConflicted || entry.unstaged != nil { return .workingTree }
    return entry.staged == nil ? nil : .staged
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
    return .file(section, key.path)
  }

  /// 一覧 `id` に合う左の列の行（「すべての変更」の行、またはその区分の見出し）。
  static func row(of id: DiffListID) -> ScmRowID? {
    switch id {
    case .allChanges: .allChanges
    case .section(let section): .section(section)
    case .pullRequestOverview, .commit: nil
    }
  }

  /// 一覧 `id` のファイルの列——合わせた列またはその区分のファイルを、パス順にその一覧の種類の差分のキーにしたもの。根は
  /// 先に Swift の文字列にそろえ、全部のキーで同じ文字列を共有する（→ `EditorDiff.Key`）。
  static func files(of id: DiffListID, root: String, in changes: ScmChanges) -> [EditorDiff.Key] {
    var root = root
    root.makeContiguousUTF8()
    return switch id {
    case .allChanges:
      changes.all.map { EditorDiff.Key(root: root, path: $0.path, kind: .allChanges) }
    case .section(let section):
      changes.files(in: section).map {
        EditorDiff.Key(root: root, path: $0.path, kind: section.diffKind)
      }
    case .pullRequestOverview, .commit: []
    }
  }
}
