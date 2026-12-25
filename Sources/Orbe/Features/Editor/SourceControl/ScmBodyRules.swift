enum ScmBodyRules {
  static func defaultList(_ changes: ScmChanges) -> DiffListID? {
    changes.all.isEmpty ? nil : .allChanges
  }

  static func canShow(_ id: DiffListID, in changes: ScmChanges) -> Bool {
    switch id {
    case .allChanges, .section: !changes.all.isEmpty
    case .pullRequestOverview, .commit: false
    }
  }

  static func returnList(of key: EditorDiff.Key, in changes: ScmChanges) -> DiffListID? {
    if let section = ScmSection(key.kind), changes.file(in: section, path: key.path) != nil {
      return .section(section)
    }
    return defaultList(changes)
  }

  static func singleKey(of key: EditorDiff.Key, in changes: ScmChanges) -> EditorDiff.Key {
    guard key.kind == .allChanges else { return key }
    let kind: EditorDiff.Kind =
      changes.file(in: .changes, path: key.path) != nil ? .workingTree : .staged
    return EditorDiff.Key(root: key.root, path: key.path, kind: kind)
  }

  static func singleKind(of entry: GitStatus.Entry) -> EditorDiff.Kind? {
    if entry.isConflicted || entry.unstaged != nil { return .workingTree }
    return entry.staged == nil ? nil : .staged
  }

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

  static func row(of key: EditorDiff.Key, in changes: ScmChanges) -> ScmRowID? {
    guard let section = ScmSection(key.kind), changes.file(in: section, path: key.path) != nil
    else { return nil }
    return .file(section, key.path)
  }

  static func row(of id: DiffListID) -> ScmRowID? {
    switch id {
    case .allChanges: .allChanges
    case .section(let section): .section(section)
    case .pullRequestOverview, .commit: nil
    }
  }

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
