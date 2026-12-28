import SwiftUI

extension EnvironmentValues {
  @Entry var openUpdateNotesURL: OpenURLAction?
}

struct UpdateNotesLinks: ViewModifier {
  private static let defaultAction = action(ExternalOpener.open)
  @Environment(\.openUpdateNotesURL) private var openURL

  static func action(_ open: @escaping (URL) -> Void) -> OpenURLAction {
    OpenURLAction { url in
      guard let safeURL = UntrustedLink(url.absoluteString, localHosts: []).webURL else {
        return .discarded
      }
      open(safeURL)
      return .handled
    }
  }

  func body(content: Content) -> some View {
    content
      .tint(Color.theme.accentPrimary)
      .environment(\.openURL, openURL ?? Self.defaultAction)
  }
}
