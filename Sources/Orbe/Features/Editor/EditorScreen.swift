enum EditorScreen: String, CaseIterable {
  case changes
  case pullRequest
  case files

  func neighbor(forward: Bool) -> EditorScreen {
    let all = Self.allCases
    let index = all.firstIndex(of: self) ?? 0
    return all[(index + (forward ? 1 : all.count - 1)) % all.count]
  }
}
