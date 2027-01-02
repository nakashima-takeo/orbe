import Foundation

enum CloudflareTransport {
  typealias Send = @Sendable (URLRequest) async throws -> (Data, URLResponse)

  enum Origin: String {
    case api = "https://api.cloudflare.com/client/v4"
    case dashboard = "https://dash.cloudflare.com"

    func url(_ path: [String]) -> URL? {
      URL(string: rawValue).map { path.reduce($0) { $0.appending(component: $1) } }
    }
  }

  private final class RedirectRefusal: NSObject, URLSessionTaskDelegate {
    func urlSession(
      _ session: URLSession, task: URLSessionTask,
      willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
    ) async -> URLRequest? { nil }
  }

  static func makeConfiguration() -> URLSessionConfiguration {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.urlCache = nil
    configuration.httpCookieStorage = nil
    configuration.urlCredentialStorage = nil
    configuration.timeoutIntervalForRequest = 20
    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    configuration.httpAdditionalHeaders = ["User-Agent": "Orbe/\(version ?? "0")"]
    return configuration
  }

  static func make(_ configuration: URLSessionConfiguration = makeConfiguration()) -> Send {
    let session = URLSession(configuration: configuration)
    return { try await session.data(for: $0, delegate: RedirectRefusal()) }
  }
}

struct CloudflareRejection: Error, Equatable {
  static let unexpectedResponse = CloudflareRejection(code: "unexpected_response")

  let status: Int?
  let code: String?
  let message: String?

  init(status: Int? = nil, code: String? = nil, message: String? = nil) {
    self.status = status
    self.code = code
    self.message = message
  }

  var isDefinite: Bool { status.map { (400..<500).contains($0) } ?? false }

  var isServerFailure: Bool { status.map { (500..<600).contains($0) } ?? false }

  var text: String {
    let parts = [code, message].compactMap { $0 }
    return parts.isEmpty ? "HTTP \(status ?? 0)" : parts.joined(separator: ": ")
  }
}

extension CloudflareRejection: LogPublicError {
  var logPublicSummary: String {
    ["rejected", status.map { "HTTP \($0)" }, code].compactMap(\.self).joined(separator: " ")
  }
}
