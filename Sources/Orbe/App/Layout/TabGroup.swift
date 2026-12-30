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

  func groupState() -> GroupState? {
    editorState.isEmpty ? nil : GroupState(root: key, editor: editorState)
  }
}
