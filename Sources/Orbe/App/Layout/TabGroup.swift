final class TabGroup {
  private(set) var key: String
  var editorState: EditorState

  init(key: String, state: EditorState? = nil) {
    self.key = key
    editorState = state ?? EditorState()
  }

  func rekey(_ key: String) {
    self.key = key
  }

  func addDocuments(of other: TabGroup) {
    guard let added = other.editorState.documents else { return }
    editorState.documents = editorState.documents?.merging(added) ?? added
  }

  func groupState() -> GroupState? {
    editorState.isEmpty ? nil : GroupState(root: key, editor: editorState)
  }
}
