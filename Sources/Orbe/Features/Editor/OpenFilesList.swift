import AppKit

struct OpenFilesRows: EditorItemListRows {
  let heading: EditorItemListRow
  let files: [EditorItemListRow.File]
  let urls: [URL]
  private let indices: [URL: Int]

  init(heading: EditorItemListRow, files: [EditorItemListRow.File], urls: [URL]) {
    self.heading = heading
    self.files = files
    self.urls = urls
    indices = Dictionary(urls.enumerated().map { ($1, $0) }) { first, _ in first }
  }

  var count: Int { files.count + 1 }

  func row(at index: Int) -> EditorItemListRow { index == 0 ? heading : .file(files[index - 1]) }

  func id(at index: Int) -> AnyHashable? { index == 0 ? nil : urls[index - 1] }

  func index(of id: AnyHashable) -> Int? {
    (id.base as? URL).flatMap { indices[$0] }.map { $0 + 1 }
  }
}

struct OpenFileDetailRows: EditorItemListRows {
  let file: EditorItemListRow.File
  let actions: [(id: OpenFileAction, title: String)]

  var count: Int { actions.count + 1 }

  func row(at index: Int) -> EditorItemListRow {
    index == 0 ? .file(file) : .action(actions[index - 1].title)
  }

  func id(at index: Int) -> AnyHashable? { index == 0 ? nil : actions[index - 1].id }

  func index(of id: AnyHashable) -> Int? {
    actions.firstIndex { $0.id == id.base as? OpenFileAction }.map { $0 + 1 }
  }
}

enum OpenFileAction: Hashable {
  case keepOpen(URL)
  case close(URL)
}

@MainActor
final class OpenFilesList: EditorItemListOwner {
  private unowned let pane: EditorPaneView

  init(pane: EditorPaneView) {
    self.pane = pane
  }

  func itemListContent() -> EditorItemListContent { pane.openFilesContent() }

  func itemListDetail(of id: AnyHashable) -> EditorItemListContent? {
    (id.base as? URL).flatMap(pane.openFileDetail)
  }

  func itemListCommit(_ id: AnyHashable) -> EditorItemListOutcome {
    if let url = id.base as? URL {
      pane.activate(url)
      return .close
    }
    switch id.base as? OpenFileAction {
    case .keepOpen(let url): pane.group?.editor.pin(url)
    case .close(let url): pane.requestClose([url])
    case nil: return .stay
    }
    return .back
  }

  func itemListPress(_ id: AnyHashable) {
    if let url = id.base as? URL { pane.requestClose([url]) }
  }

  func itemListMenu(for id: AnyHashable) -> NSMenu? {
    (id.base as? URL).flatMap(pane.openFileMenu)
  }
}
