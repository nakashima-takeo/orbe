import AppKit

/// UI 層が共用するクリップボード書込窓口。
/// テスト隔離では `TestIsolation.beginCase()` がケース専用の `NSPasteboard` へ差し替える。
enum AppPasteboard {
  nonisolated(unsafe) static var current: NSPasteboard = .general

  @MainActor
  static func copy(_ text: String) {
    let pasteboard = current
    pasteboard.clearContents()
    pasteboard.setString(text, forType: .string)
  }
}
