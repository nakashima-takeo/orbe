struct WorktreeSourceList: Equatable {
  enum Row: Hashable, Identifiable {
    case heading(WorktreeSource.Kind)
    case loading
    case reason(String, of: WorktreeSource.Kind)
    case status(String)
    case source(WorktreeSource)

    var id: Self { self }
  }

  let local: Loading<WorktreeSources>
  let latest: Loading<WorktreeSources>

  var newBranch: WorktreeSource.ID? { local.value?.newBranch ?? latest.value?.newBranch }

  private var shown: WorktreeSources { latest.value ?? local.value ?? WorktreeSources() }

  func rows(of kind: WorktreeSource.Kind) -> [Row] {
    let group = shown[kind]
    if group.items.isEmpty, latest == .loading { return [.loading] }
    let rows = rows(in: group, of: kind)
    return rows.isEmpty && latest != .failed ? [.status(kind.emptyText)] : rows
  }

  func rows(matching word: String) -> [Row] {
    let found = shown.search(word)
    let rows = found.flatMap { kind, group in
      let rows = rows(in: group, of: kind)
      return rows.isEmpty ? [] : [.heading(kind)] + rows
    }
    guard found.allSatisfy(\.group.items.isEmpty) else { return rows }
    let status: Row =
      switch latest {
      case .loading: .loading
      case .loaded: .status("一致する項目がありません")
      case .failed: .status(Self.failedText)
      }
    return [status] + rows
  }

  static let failedText = "更新に失敗"

  private func rows(in group: WorktreeSources.Group, of kind: WorktreeSource.Kind) -> [Row] {
    (group.message.map { [.reason($0, of: kind)] } ?? []) + group.items.map(Row.source)
  }
}

extension WorktreeSource.Kind {
  var name: String {
    switch self {
    case .branch: "ブランチ"
    case .issue: "Issue"
    case .pullRequest: "PR"
    }
  }

  fileprivate var emptyText: String {
    switch self {
    case .branch: "候補なし"
    case .issue: "open な Issue はありません"
    case .pullRequest: "open な PR はありません"
    }
  }
}

extension Loading {
  fileprivate var value: Value? {
    if case .loaded(let value) = self { value } else { nil }
  }
}
