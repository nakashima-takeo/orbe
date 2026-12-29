import Foundation

extension ProjectSearch {
  struct Opening: Equatable {
    let mode: EditorSession.OpenMode
    let focusesText: Bool

    static let browse = Opening(mode: .preview, focusesText: false)
    static let step = Opening(mode: .preview, focusesText: true)
    static let commit = Opening(mode: .pinned, focusesText: true)
  }

  func open(_ id: RowID, _ opening: Opening) {
    navigation.drop()
    onOpen(id, opening)
  }

  func openSelectedMatch() {
    guard let selection, selection.match != nil else { return }
    open(selection, .browse)
  }

  func click(_ id: RowID) {
    select(id)
    guard id.match != nil else {
      toggleCollapse(id.path)
      return
    }
    open(id, .browse)
  }

  func doubleClick(_ id: RowID) {
    guard id.match != nil else { return }
    select(id)
    open(id, .commit)
  }
}
