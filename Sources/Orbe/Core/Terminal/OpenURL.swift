import AppKit
import GhosttyKit
import UniformTypeIdentifiers

enum OpenURL {
  enum Kind {
    case unknown
    case text, html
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
