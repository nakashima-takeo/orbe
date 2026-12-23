import AppKit
import GhosttyKit
import UniformTypeIdentifiers

/// libghostty の OPEN_URL アクションの種類と、libghostty が画面の内容を書き出したファイル（`text`・`html`）を開く処理。
/// 端末のリンク（`unknown`・`osc8`）は `UntrustedLink` の判定を通す。
enum OpenURL {
  enum Kind {
    /// 画面の文字列から正規表現で見つけたリンク。未知の種類もここに倒し、判定を通す。
    case unknown
    /// libghostty が画面の内容を書き出したファイル。リンクではない。
    case text, html
    /// OSC 8 ハイパーリンク。
    case osc8

    init(_ c: ghostty_action_open_url_kind_e) {
      switch c {
      case GHOSTTY_ACTION_OPEN_URL_KIND_TEXT: self = .text
      case GHOSTTY_ACTION_OPEN_URL_KIND_HTML: self = .html
      case GHOSTTY_ACTION_OPEN_URL_KIND_OSC8: self = .osc8
      default: self = .unknown
      }
    }
  }

  /// ファイルを macOS の作法で開く（メインスレッドで呼ぶこと）。
  /// text は既定テキストエディタ（拡張子既定 → プレーンテキスト既定の順）、
  /// それ以外は URL の既定アプリで開く。
  static func open(kind: Kind, url: URL) {
    if kind == .text,
      let editor = NSWorkspace.shared.defaultApplicationURL(forExtension: url.pathExtension)
        ?? NSWorkspace.shared.defaultTextEditor
    {
      NSWorkspace.shared.open(
        [url], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration())
      return
    }
    NSWorkspace.shared.open(url)
  }
}

extension NSWorkspace {
  fileprivate var defaultTextEditor: URL? {
    defaultApplicationURL(forContentType: UTType.plainText.identifier)
  }

  fileprivate func defaultApplicationURL(forContentType contentType: String) -> URL? {
    LSCopyDefaultApplicationURLForContentType(contentType as CFString, .all, nil)?
      .takeRetainedValue() as? URL
  }

  fileprivate func defaultApplicationURL(forExtension ext: String) -> URL? {
    guard let uti = UTType(filenameExtension: ext) else { return nil }
    return defaultApplicationURL(forContentType: uti.identifier)
  }
}
