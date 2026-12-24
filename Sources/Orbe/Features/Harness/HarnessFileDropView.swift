import AppKit

/// ハーネス面の全面でファイルのドロップを受ける最前面の非対話ビュー。受けられる間だけ枠を出す。
/// クリックと文字列のドラッグは下のビューへ通す。
final class HarnessFileDropView: NSView {
  var canReceive: () -> Bool = { false }
  var onDrop: ([URL]) -> Bool = { _ in false }
  private let indicator = NSBox()

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    registerForDraggedTypes([.fileURL])
    indicator.boxType = .custom
    indicator.titlePosition = .noTitle
    indicator.cornerRadius = Theme.Radius.md
    indicator.borderWidth = Theme.Stroke.focusRing
    indicator.borderColor = Theme.Color.accentFocus
    indicator.fillColor = Theme.Color.hoverFill
    indicator.isHidden = true
    addSubview(indicator)
  }

  required init?(coder: NSCoder) { fatalError("not supported") }

  override func layout() {
    super.layout()
    let inset = bounds.insetBy(dx: Theme.Space.step, dy: Theme.Space.step)
    indicator.frame = inset.isNull ? .zero : inset
  }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
    updateAcceptance(sender)
  }

  override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
    updateAcceptance(sender)
  }

  override func draggingExited(_ sender: (any NSDraggingInfo)?) {
    indicator.isHidden = true
  }

  override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    indicator.isHidden = true
    guard
      let urls = sender.draggingPasteboard.readObjects(
        forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
      !urls.isEmpty
    else { return false }
    return onDrop(urls)
  }

  private func updateAcceptance(_ sender: any NSDraggingInfo) -> NSDragOperation {
    let accepts = sender.draggingSourceOperationMask.contains(.copy) && canReceive()
    indicator.isHidden = !accepts
    return accepts ? .copy : []
  }
}
