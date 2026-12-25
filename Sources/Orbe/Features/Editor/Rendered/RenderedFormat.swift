import Foundation

enum DocumentForm {
  case code
  case rendered
}

enum RenderedFormat {
  case markdown
  case svg

  init?(_ url: URL) {
    switch url.pathExtension.lowercased() {
    case "md", "markdown": self = .markdown
    case "svg": self = .svg
    default: return nil
    }
  }
}
