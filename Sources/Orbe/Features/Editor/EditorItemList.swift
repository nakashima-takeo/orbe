import AppKit
import OrbeEditorCore

enum EditorItemListRow: Equatable {
  case heading(title: String, count: Int, key: String?)
  case file(File)
  case action(String, key: String? = nil)
  case parent(title: String, count: Int?, icon: ParentIcon = .list)

  enum ParentIcon: Equatable {
    case list
    case overview
  }

  struct File: Equatable {
    let name: String
    var isItalic = false
    var isDimmed = false
    let directory: String
    var tags: [String] = []
    var mark = Mark.none
    var badge: GitStatus.Badge?
    var closeLabel: String?
    var markLabel: String?
  }

  enum Mark: Equatable {
    case none
    case close
    case unsaved
    case diskChanged
  }
}

extension EditorItemListRow.Mark {
  @MainActor init(_ document: EditorDocument) {
    if document.isDiskChanged {
      self = .diskChanged
    } else {
      self = document.isDirty ? .unsaved : .none
    }
  }

  @MainActor static func closable(_ document: EditorDocument) -> Self {
    let mark = Self(document)
    return mark == .none ? .close : mark
  }
}

protocol EditorItemListRows {
  var count: Int { get }
  func row(at index: Int) -> EditorItemListRow
  func id(at index: Int) -> AnyHashable?
  func index(of id: AnyHashable) -> Int?
}

struct EditorItemListHint {
  let key: EditorKeyCap.Content
  let label: String
}

struct EditorItemListContent {
  let rows: any EditorItemListRows
  let initialSelection: AnyHashable?
  let hints: [EditorItemListHint]
}

enum EditorItemListOutcome {
  case close
  case stay
  case back
}

@MainActor
protocol EditorItemListOwner: AnyObject {
  func itemListContent() -> EditorItemListContent
  func itemListDetail(of id: AnyHashable) -> EditorItemListContent?
  func itemListCommit(_ id: AnyHashable) -> EditorItemListOutcome
  func itemListPress(_ id: AnyHashable)
  func itemListMenu(for id: AnyHashable) -> NSMenu?
}

extension EditorItemListOwner {
  func itemListMenu(for id: AnyHashable) -> NSMenu? { nil }
}

@MainActor @Observable
final class EditorItemList {
  private(set) var isOpen = false
  private(set) var content: EditorItemListContent?
  @ObservationIgnored private(set) weak var owner: EditorItemListOwner?
  @ObservationIgnored private(set) var detail: (id: AnyHashable, index: Int)?
  @ObservationIgnored private(set) var selection: AnyHashable?
  @ObservationIgnored private var rowsVersion = 0
  @ObservationIgnored var emoji: NSFont?
  @ObservationIgnored private(set) lazy var list = RowList(
    source: EditorItemListSource(itemList: self), rowHeight: Theme.Layout.editorItemListRow,
    trailingSpace: false)
  @ObservationIgnored var onOpen: () -> Void = {}
  @ObservationIgnored var onClose: (EditorDismissal) -> Void = { _ in }
  @ObservationIgnored var onResize: () -> Void = {}
  @ObservationIgnored private(set) var wantsFocus = false

  var hints: [EditorItemListHint] { content?.hints ?? [] }

  var rowCount: Int { content?.rows.count ?? 0 }

  func open(_ owner: EditorItemListOwner) {
    guard !isOpen else { return }
    let content = owner.itemListContent()
    guard content.rows.count > 0 else { return }
    self.owner = owner
    detail = nil
    isOpen = true
    show(content, selecting: content.initialSelection)
    onOpen()
    if let selection { list.center(selection) }
  }

  func close(_ dismissal: EditorDismissal) {
    guard isOpen else { return }
    isOpen = false
    owner = nil
    detail = nil
    selection = nil
    wantsFocus = false
    onClose(dismissal)
  }

  func requestFocus() {
    wantsFocus = true
    list.list.applyFocusRequest()
  }

  func focusRequestDidApply() {
    wantsFocus = false
  }

  func contentDidChange() {
    guard isOpen, let owner else { return }
    guard let detail else {
      let next = owner.itemListContent()
      guard next.rows.count > 0 else { return close(.itemGone) }
      show(next, keeping: selection)
      return
    }
    if let content = owner.itemListDetail(of: detail.id) {
      show(content, keeping: selection)
    } else {
      let next = owner.itemListContent()
      guard next.rows.count > 0 else { return close(.itemGone) }
      back(to: next)
    }
  }

  func perform(_ key: RowListKey.Action) {
    guard isOpen else { return }
    switch key {
    case .up: move(by: -1)
    case .down: move(by: 1)
    case .right: enterDetail()
    case .left: if detail != nil, let owner { back(to: owner.itemListContent()) }
    case .enter: if let selection { commit(selection) }
    case .escape: close(.escape)
    }
  }

  func commit(_ id: AnyHashable) {
    guard isOpen, let owner else { return }
    selection = id
    reflectSelection()
    apply(owner.itemListCommit(id))
  }

  func press(_ id: AnyHashable) {
    guard isOpen, let owner else { return }
    owner.itemListPress(id)
  }

  func menu(for id: AnyHashable) -> NSMenu? {
    detail == nil ? owner?.itemListMenu(for: id) : nil
  }

  func select(_ id: AnyHashable) {
    selection = id
    reflectSelection()
  }

  func focusDidLeave() {
    close(.focusLeft)
  }

  private func apply(_ outcome: EditorItemListOutcome) {
    guard isOpen, let owner else { return }
    switch outcome {
    case .close: close(.owner)
    case .stay: break
    case .back: if detail != nil { back(to: owner.itemListContent()) }
    }
  }

  private func enterDetail() {
    guard detail == nil, let owner, let selection, let content,
      let index = content.rows.index(of: selection),
      let detailContent = owner.itemListDetail(of: selection)
    else { return }
    detail = (selection, index)
    show(detailContent, selecting: detailContent.initialSelection)
  }

  private func back(to listContent: EditorItemListContent) {
    guard let detail else { return }
    self.detail = nil
    let rows = listContent.rows
    let selected =
      rows.index(of: detail.id) != nil ? detail.id : selectable(near: detail.index, in: rows)
    show(listContent, selecting: selected)
  }

  private func show(_ next: EditorItemListContent, keeping kept: AnyHashable?) {
    let oldIndex = kept.flatMap { id in content?.rows.index(of: id) }
    let selected: AnyHashable? =
      if let kept, next.rows.index(of: kept) != nil {
        kept
      } else {
        oldIndex.flatMap { selectable(near: $0, in: next.rows) } ?? next.initialSelection
      }
    show(next, selecting: selected)
  }

  private func show(_ next: EditorItemListContent, selecting selected: AnyHashable?) {
    let resized = next.rows.count != rowCount
    content = next
    selection = selected
    rowsVersion += 1
    reflectSelection()
    if resized { onResize() }
  }

  private func move(by step: Int) {
    guard let rows = content?.rows, rows.count > 0 else { return }
    let start =
      selection.flatMap(rows.index(of:)).map { $0 + step } ?? (step > 0 ? 0 : rows.count - 1)
    var index = start
    while index >= 0, index < rows.count {
      if let id = rows.id(at: index) {
        selection = id
        reflectSelection()
        return
      }
      index += step
    }
  }

  private func selectable(near index: Int, in rows: any EditorItemListRows) -> AnyHashable? {
    guard rows.count > 0 else { return nil }
    let start = min(index, rows.count - 1)
    for candidate in start..<rows.count { if let id = rows.id(at: candidate) { return id } }
    for candidate in stride(from: start - 1, through: 0, by: -1) {
      if let id = rows.id(at: candidate) { return id }
    }
    return nil
  }

  private func reflectSelection() {
    list.update(rowsVersion: rowsVersion, selection: selection, emoji: emoji, wantsFocus: false)
  }
}
