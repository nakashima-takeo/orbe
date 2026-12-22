import AppKit

/// ハーネス面へのファイル・フォルダのドロップ（受理の判定・入力欄への焦点の着地・パスの挿入）。
extension HarnessTabHostView {
  func installFileDropView() {
    fileDropView.frame = bounds
    fileDropView.autoresizingMask = [.width, .height]
    fileDropView.canReceive = { [weak self] in self?.canReceiveFileDrop ?? false }
    fileDropView.onDrop = { [weak self] urls in self?.receiveDroppedFiles(urls) ?? false }
    addSubview(fileDropView)
  }

  /// 焦点の所在は問わない（Finder や別の欄に焦点があるままのドロップも受ける）。
  private var canReceiveFileDrop: Bool {
    guard let window, window.attachedSheet == nil,
      !isHiddenOrHasHiddenAncestor, !isHostOverlayPresented()
    else { return false }
    return streamModel?.canReceiveFileDrop(in: window) == true
  }

  /// 落とされたパスを入力欄のカーソル位置へ入れる。選択中の文字は消さず、その直後へ入れる。
  private func receiveDroppedFiles(_ urls: [URL]) -> Bool {
    guard canReceiveFileDrop, let window, let streamModel else { return false }
    streamModel.focusCoordinator.preferComposer()
    focus(in: window)
    guard let composer = streamModel.focusCoordinator.composerTextView,
      window.firstResponder === composer
    else { return false }
    composer.confirmComposition()
    composer.setSelectedRange(
      NSRange(location: NSMaxRange(composer.selectedRange()), length: 0))
    composer.insertPlainText(
      HarnessDroppedPaths.text(for: urls, cwd: streamModel.resolvedCwdPath()))
    (window as? OrbeWindow)?.bringToFront()
    return true
  }
}
