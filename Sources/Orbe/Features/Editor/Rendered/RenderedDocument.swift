import AppKit
import OrbeEditorCore

@MainActor
protocol RenderedDocumentHost: AnyObject {
  func openLink(_ raw: String, heading: String?)
  func hoveredLinkDidChange(_ url: String?, at windowPoint: NSPoint?)
  func renderedMatchCountDidChange(selected: Int?, total: Int, limited: Bool)
  func consumeEscape() -> Bool
  func renderedContextMenu() -> NSMenu
  func renderedViewDidFail(_ rendered: RenderedDocument)
}

@MainActor
class RenderedDocument {
  static let refreshDelay: TimeInterval = 0.1

  let stack: DocumentStack
  weak var host: (any RenderedDocumentHost)?
  let view: RenderedView
  private var version: Int?
  private var showing: Task<Void, Never>?
  private let refresh = EditorDelay()

  init(stack: DocumentStack, view: RenderedView) {
    self.stack = stack
    self.view = view
  }

  var document: EditorDocument { stack.document }

  var isShown: Bool { view.client === self }

  func showContent() async {}

  func didReceive(_ kind: String, _ message: [String: Any], at point: NSPoint?) {}

  func reveal(_ position: ReadingPosition) {
    stack.didRead(DocumentStack.RenderedPlace(position: position, shift: 0))
  }

  func reveal(heading: String) {}

  func remoteImagesDidChange() {}

  var finder: (any EditorFinder)? { nil }

  var isSelectable: Bool { false }

  var selectedText: String { "" }

  func picture(version: Int) -> TextRope? { nil }

  func prepareToShow() -> Bool {
    guard !isShown else {
      if version != document.version { show() }
      return false
    }
    view.lend(to: self)
    stack.holdPlace()
    show()
    return true
  }

  func release() {
    showing?.cancel()
    refresh.cancel()
    version = nil
    view.giveBack(from: self)
  }

  func documentDidMove() { view.documentDidMove(self) }

  func textDidChange() {
    guard isShown else { return }
    refresh.run(after: Self.refreshDelay) { [weak self] in
      guard let self, view.isVisible else { return }
      _ = prepareToShow()
    }
  }

  final func show() {
    showing?.cancel()
    version = document.version
    showing = Task { [weak self] in await self?.showContent() }
  }

  final func viewDidFail() {
    host?.renderedViewDidFail(self)
  }
}

extension Task where Success == Void, Failure == Never {
  @MainActor
  func ends(within seconds: TimeInterval) async -> Bool {
    await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
      var waiting: CheckedContinuation<Bool, Never>? = continuation
      Task { @MainActor in
        await value
        waiting.take()?.resume(returning: true)
      }
      Task { @MainActor in
        try? await Task<Never, Never>.sleep(for: .seconds(seconds))
        waiting.take()?.resume(returning: false)
      }
    }
  }
}
