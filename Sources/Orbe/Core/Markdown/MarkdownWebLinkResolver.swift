import Foundation
import OrbeEditorCore

struct MarkdownWebLinkResolver: MarkdownLinkResolver {
  private static let quickCheckSchemes: LinkDetector.Schemes = [.web, .mailto]
  private static let detectedSchemes: LinkDetector.Schemes = [.web, .file, .mailto]

  func resolveDestination(_ raw: String) -> URL? {
    UntrustedLink(raw, localHosts: []).webURL
  }

  func detectLinks(
    in text: String, continuesBefore: Bool, continuesAfter: Bool
  ) -> [(range: Range<String.Index>, link: URL)] {
    guard LinkDetector.mayContainLinks(text.utf16, schemes: Self.quickCheckSchemes) else {
      return []
    }
    return LinkDetector.links(in: text, schemes: Self.detectedSchemes).compactMap { detected in
      guard let range = Range(detected.range, in: text),
        let url = UntrustedLink(detected.raw, localHosts: []).webURL
      else { return nil }
      return (range: range, link: url)
    }
  }
}
