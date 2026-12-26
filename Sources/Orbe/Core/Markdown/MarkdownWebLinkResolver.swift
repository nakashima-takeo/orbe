import Foundation
import OrbeEditorCore

struct MarkdownWebLinkResolver: MarkdownLinkResolver {
  var bareURLSchemes: LinkDetector.Schemes { [.web, .mailto] }

  func resolveDestination(_ raw: String) -> URL? {
    UntrustedLink(raw, localHosts: []).webURL
  }

  func resolveBareURL(_ raw: String) -> URL? {
    UntrustedLink(raw, localHosts: []).webURL
  }
}
