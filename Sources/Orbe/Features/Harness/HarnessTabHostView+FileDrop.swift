import AppKit

extension HarnessTabHostView {
  func installFileDropView() {
    fileDropView.frame = bounds
    fileDropView.autoresizingMask = [.width, .height]
    fileDropView.canReceive = { [weak self] in self?.canReceiveFileDrop ?? false }
    fileDropView.onDrop = { [weak self] urls in self?.receiveDroppedFiles(urls) ?? false }
    addSubview(fileDropView)
  }

  private var canReceiveFileDrop: Bool {
    guard let window, window.attachedSheet == nil,
      !isHiddenOrHasHiddenAncestor, !isHostOverlayPresented()
    else { return false }
    return streamModel?.canReceiveFileDrop(in: window) == true
  }

  private func receiveDroppedFiles(_ urls: [URL]) -> Bool {
    guard canReceiveFileDrop, let window, let streamModel else { return false }
    streamModel.focusCoordinator.preferComposer()
    focus(in: window)
    guard let composer = streamModel.focusCoordinator.composerTextView,
      window.firstResponder === composer
    else { return false }
    composer.confirmComposition()
    let caret = NSMaxRange(composer.selectedRange())
    composer.setSelectedRange(NSRange(location: caret, length: 0))
    let preceding = (composer.string as NSString).substring(to: caret).last
    let separator = preceding?.isWhitespace == false ? " " : ""
    composer.insertPlainText(
      separator + HarnessDroppedPaths.text(for: urls, cwd: streamModel.resolvedCwdPath()))
    (window as? OrbeWindow)?.bringToFront()
    return true
  }
}
