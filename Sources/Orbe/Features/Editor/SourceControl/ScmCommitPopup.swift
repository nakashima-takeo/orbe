import AppKit
import SwiftUI

@MainActor @Observable
final class ScmCommitPopup {
  enum MenuItem: Hashable {
    case amend
    case commitAndPush
    case undo
  }

  let panel: ScmPanel
  let menu = EditorItemList()
  @ObservationIgnored private weak var popup: EditorPopup?
  @ObservationIgnored private var menuSnapshot: ScmCommitSnapshot?
  @ObservationIgnored private var wantsFieldFocus = false
  @ObservationIgnored weak var field: MessageTextView?
  @ObservationIgnored private var isClosing = false
  @ObservationIgnored var language: () -> Language = { .systemDefault }
  @ObservationIgnored var menuDidClose: (EditorDismissal) -> Void = { _ in }

  init(panel: ScmPanel, popup: EditorPopup) {
    self.panel = panel
    self.popup = popup
    panel.control.addObserver(self)
    menu.onClose = { [weak self] dismissal in
      guard let self else { return }
      menuDidClose(dismissal)
      guard dismissal.returnsFocus, !isClosing else { return }
      focusField()
    }
  }

  var isOpen: Bool { popup?.isOpen == true && popup?.owner === self }

  func toggle() {
    popup?.toggle(self)
  }

  func open() {
    popup?.open(self)
  }

  func close(_ dismissal: EditorDismissal) {
    guard isOpen else { return }
    popup?.close(dismissal)
  }

  func applyFieldFocus() {
    guard wantsFieldFocus, isOpen, let field, let window = field.window else { return }
    wantsFieldFocus = false
    window.makeFirstResponder(field)
  }

  private func focusField() {
    wantsFieldFocus = true
    applyFieldFocus()
  }

  func toggleMenu() {
    if menu.isOpen {
      menu.close(.toggle)
    } else {
      menu.open(self)
      menu.requestFocus()
    }
  }

  func pressGround() {
    menu.close(.outsidePress)
  }
}

extension ScmCommitPopup: EditorPopupOwner {
  func popupContent() -> AnyView {
    AnyView(ScmCommitPopupView(owner: self))
  }

  func popupDidOpen() {
    focusField()
  }

  func popupWillClose(_ dismissal: EditorDismissal) {
    isClosing = true
    defer { isClosing = false }
    panel.confirmComposition()
    menu.close(dismissal)
    wantsFieldFocus = false
  }

  func popupKeyEquivalent(_ event: NSEvent) -> Bool {
    let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
    guard flags == [.command] else { return false }
    switch event.specialKey {
    case .carriageReturn?, .enter?, .newline?:
      if !event.isARepeat { panel.commitFromMessage(andPush: true) }
      return true
    default:
      return false
    }
  }
}

extension ScmCommitPopup: EditorItemListOwner {
  func itemListContent() -> EditorItemListContent {
    let snapshot = panel.commitSnapshot()
    menuSnapshot = snapshot
    let language = self.language()
    let state = snapshot.state
    return EditorItemListContent(
      rows: ScmCommitMenuRows(items: [
        .init(
          id: .amend, title: L10n.string(.editorScmAmend, language), isEnabled: state.canAmend),
        .init(
          id: .commitAndPush, title: L10n.string(.editorScmCommitAndPush, language), key: "⌘↵",
          isEnabled: state.canCommitAndPush),
        .init(id: .undo, title: L10n.string(.editorScmUndo, language), isEnabled: state.canUndo),
      ]),
      initialSelection: nil, hints: [])
  }

  func itemListDetail(of id: AnyHashable) -> EditorItemListContent? { nil }

  func itemListCommit(_ id: AnyHashable) -> EditorItemListOutcome {
    guard let snapshot = menuSnapshot, let item = id.base as? MenuItem else { return .close }
    switch item {
    case .amend: snapshot.amend()
    case .commitAndPush: snapshot.commitAndPush()
    case .undo: snapshot.undoLastCommit()
    }
    return .close
  }

  func itemListPress(_ id: AnyHashable) {}
}

extension ScmCommitPopup: SourceControlObserver {
  func sourceControl(
    _ control: SourceControl, firstStepDidFinish operation: SourceControl.Operation,
    outcome: SourceControl.FirstStepOutcome
  ) {
    guard outcome == .passed, [.commit, .amend, .commitAndPush].contains(operation.kind) else {
      return
    }
    close(.owner)
  }

  func sourceControl(_ control: SourceControl, operationDidFinish kind: SourceControl.Kind) {}
}

struct ScmCommitMenuRows: EditorItemListRows {
  struct Item {
    let id: ScmCommitPopup.MenuItem
    let title: String
    var key: String?
    let isEnabled: Bool
  }

  let items: [Item]

  var count: Int { items.count }

  func row(at index: Int) -> EditorItemListRow {
    .action(items[index].title, key: items[index].key)
  }

  func id(at index: Int) -> AnyHashable? { items[index].isEnabled ? items[index].id : nil }

  func index(of id: AnyHashable) -> Int? {
    items.firstIndex { $0.isEnabled && $0.id == id.base as? ScmCommitPopup.MenuItem }
  }
}
