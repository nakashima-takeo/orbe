import Foundation

struct RelayAddress: Equatable {
  let url: URL
  let name: String
  let subdomain: String

  init?(_ url: URL) {
    let form = #/https://(orbe-relay-[0-9a-f]{16})\.([a-z0-9-]{1,63})\.workers\.dev/#
    guard let match = url.absoluteString.wholeMatch(of: form) else { return nil }
    self.url = url
    name = String(match.1)
    subdomain = String(match.2)
  }

  init?(name: String = Self.newName(), subdomain: String) {
    guard let url = URL(string: "https://\(name).\(subdomain).workers.dev") else { return nil }
    self.init(url)
  }

  static func newSubdomain() -> String { "orbe-" + randomDigits() }

  private static func newName() -> String { "orbe-relay-" + randomDigits() }

  private static func randomDigits() -> String {
    String(format: "%016llx", UInt64.random(in: .min ... .max))
  }
}
