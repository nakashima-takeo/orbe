import Foundation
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
    if kind == .text {
      let extType = url.pathExtension.isEmpty ? nil : UTType(filenameExtension: url.pathExtension)
      if let extType, ExternalOpener.open(url, for: extType) { return }
      if extType != .plainText, ExternalOpener.open(url, for: .plainText) { return }
    }
    ExternalOpener.open(url)
  }
}
