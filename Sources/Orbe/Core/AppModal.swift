import AppKit

// アプリモーダルの警告とファイル選択の出し方。最前面固定の主窓（`.floating`）の裏へ回らないウィンドウレベルを明示する。

extension NSAlert {
  @discardableResult
  func runAppModal() -> NSApplication.ModalResponse {
    window.level = .modalPanel
    return runModal()
  }
}

extension NSOpenPanel {
  func runAppModal() -> NSApplication.ModalResponse {
    level = .modalPanel
    return runModal()
  }
}
