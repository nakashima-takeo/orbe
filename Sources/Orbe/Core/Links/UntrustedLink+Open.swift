import Foundation
import UniformTypeIdentifiers

extension UntrustedLink.Target {
  func open(
    openText: (URL, UntrustedLink.LineTarget?) -> Void = { url, _ in
      Self.openInExternalEditor(url)
    }
  ) {
    switch self {
    case .url(let url):
      ExternalOpener.open(url)
    case .text(let url, let lines):
      openText(url, lines)
    case .typed(let url, let type):
      Self.open(url, withDefaultAppFor: type)
    case .folder(let url):
      ExternalOpener.openFolder(url)
    }
  }

  private static func openInExternalEditor(_ url: URL) {
    if let editor = EditorLauncher.resolve() {
      EditorLauncher.open(url.path, editor: editor)
    } else {
      Self.open(url, withDefaultAppFor: .plainText)
    }
  }

  private static func open(_ url: URL, withDefaultAppFor type: UTType) {
    if !ExternalOpener.open(url, for: type) {
      FinderReveal.show(url)
    }
  }
}
