import Foundation
import OrbeEditorCore

struct MarkdownWebLinkResolver: MarkdownLinkResolver {
  private static let schemes: LinkDetector.Schemes = [.web, .mailto]

  func resolveDestination(_ raw: String) -> URL? {
    UntrustedLink(raw, localHosts: []).webURL
  }

  func detectLinks(
    in text: String, before: MarkdownInlineBoundary, after: MarkdownInlineBoundary
  ) -> [(range: Range<String.Index>, link: URL)] {
    guard LinkDetector.mayContainLinks(text.utf16, schemes: Self.schemes) else { return [] }
    return LinkDetector.links(in: text, schemes: Self.schemes).compactMap { detected in
      guard let range = Range(detected.range, in: text),
        let url = UntrustedLink(detected.raw, localHosts: []).webURL
      else { return nil }
      return (range: range, link: url)
    }
  }
}
