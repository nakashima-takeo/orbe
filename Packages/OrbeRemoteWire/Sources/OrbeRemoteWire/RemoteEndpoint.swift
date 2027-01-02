import Foundation

public enum RemoteEndpoint: Equatable, Sendable {
  case tailscale(host: String, port: UInt16)
  case relay(URL)

  // Mac とデバイスは、この文字列の完全一致で宛先を比べる。書き方を変えると、正しい Mac を拒む。
  public var text: String {
    switch self {
    case .tailscale(let host, let port): "[\(host)]:\(port)"
    case .relay(let url): url.absoluteString
    }
  }
}

// 宛先は、囲むオブジェクトの項目に、どちらか一方だけを入れる。
extension RemoteEndpoint: Codable {
  private enum CodingKeys: CodingKey {
    case relay
    case host
    case port
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    guard let text = try container.decodeIfPresent(String.self, forKey: .relay) else {
      self = .tailscale(
        host: try container.decode(String.self, forKey: .host),
        port: try container.decode(UInt16.self, forKey: .port))
      return
    }
    guard let url = URL(string: text, encodingInvalidCharacters: false), url.scheme == "https",
      url.host() != nil
    else {
      throw DecodingError.dataCorruptedError(
        forKey: .relay, in: container, debugDescription: "not an https URL")
    }
    self = .relay(url)
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    switch self {
    case .tailscale(let host, let port):
      try container.encode(host, forKey: .host)
      try container.encode(port, forKey: .port)
    case .relay(let url): try container.encode(url.absoluteString, forKey: .relay)
    }
  }
}

// 中継の URL を知る人は、中継へ要求を送れる。
extension RemoteEndpoint: SecretHolding {}
