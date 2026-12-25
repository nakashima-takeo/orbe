import AppKit
import UniformTypeIdentifiers

extension UntrustedLink.Target {
  func open(
    openText: (URL, UntrustedLink.LineTarget?) -> Void = { url, _ in
      Self.openInExternalEditor(url)
    }
  ) {
    let workspace = NSWorkspace.shared
    switch self {
    case .url(let url):
      workspace.open(url)
    case .text(let url, let lines):
      openText(url, lines)
    case .typed(let url, let type):
      Self.open(url, withDefaultAppFor: type)
    case .folder(let url):
      workspace.selectFile(nil, inFileViewerRootedAtPath: url.path)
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
    let workspace = NSWorkspace.shared
    guard let app = workspace.urlForApplication(toOpen: type) else {
      FinderReveal.show(url)
      return
    }
    workspace.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
  }
}
