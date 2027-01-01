import Foundation
import OrbeRemoteWire
import os

struct APNsRequest {
  let destination: PushDestination
  let collapseId: String
  let expiration: Int
  let body: Data
}

enum APNsResult: Equatable {
  case sent
  case tokenExpired(reason: String)
  case keyRejected(reason: String)
  case destinationInvalid(reason: String, since: Date?)
  case serverFailed(reason: String)
  case retry(reason: String)
  case undeliverable(reason: String)

  var logPublicKind: String {
    switch self {
    case .sent: "sent"
    case .tokenExpired: "tokenExpired"
    case .keyRejected: "keyRejected"
    case .destinationInvalid: "destinationInvalid"
    case .serverFailed: "serverFailed"
    case .retry: "retry"
    case .undeliverable: "undeliverable"
    }
  }
}

extension APNsResult {
  private struct Refusal: Decodable {
    let reason: String
    let timestamp: Double?
  }

  init(status: Int, body: Data) {
    let refusal = try? JSONDecoder().decode(Refusal.self, from: body)
    let reason = refusal?.reason ?? "HTTP \(status)"
    switch (status, reason) {
    case (200, _): self = .sent
    case (403, "ExpiredProviderToken"): self = .tokenExpired(reason: reason)
    case (403, _), (400, "TopicDisallowed"): self = .keyRejected(reason: reason)
    case (410, _), (400, "BadDeviceToken"), (400, "DeviceTokenNotForTopic"):
      let since = refusal?.timestamp.map { Date(timeIntervalSince1970: $0 / 1000) }
      self = .destinationInvalid(reason: reason, since: since)
    case (429, _), (400, "IdleTimeout"): self = .retry(reason: reason)
    case (500..., _): self = .serverFailed(reason: reason)
    default: self = .undeliverable(reason: reason)
    }
  }
}

enum APNsTransport {
  typealias Send = @Sendable (URLRequest) async throws -> (Data, URLResponse)

  nonisolated(unsafe) static var makeOverride: (() -> Send)?

  static func make() -> Send {
    if let makeOverride { return makeOverride() }
    let session = URLSession(configuration: .ephemeral)
    return { try await session.data(for: $0) }
  }
}

@MainActor
final class APNsClient {
  private static let tokenLifetime: TimeInterval = 50 * 60

  private let key: PushKey
  private let teamId: String
  private let clock: TimerClock
  private let date: () -> Date
  // 同じ接続で違う鍵のトークンを送ると、Apple が拒否する。
  private let transport = APNsTransport.make()
  private var token: (text: String, renewal: TimerClock.Instant)?

  init(key: PushKey, teamId: String, clock: TimerClock, date: @escaping () -> Date) {
    self.key = key
    self.teamId = teamId
    self.clock = clock
    self.date = date
  }

  func send(_ request: APNsRequest) async -> APNsResult {
    let result = await attempt(request)
    guard case .tokenExpired = result else { return result }
    token = nil
    return await attempt(request)
  }

  private func attempt(_ request: APNsRequest) async -> APNsResult {
    do {
      let (body, response) = try await transport(urlRequest(for: request))
      let status = (response as? HTTPURLResponse)?.statusCode ?? 0
      let result = APNsResult(status: status, body: body)
      if result != .sent {
        Log.push.warning(
          """
          not sent: HTTP \(status, privacy: .public) \(result.logPublicKind, privacy: .public) \
          (\(String(describing: result), privacy: .private))
          """)
      }
      return result
    } catch {
      Log.push.warning("not sent: \(Log.errorSummary(error), privacy: .public)")
      return .retry(reason: error.localizedDescription)
    }
  }

  private func urlRequest(for request: APNsRequest) throws -> URLRequest {
    let host =
      switch request.destination.environment {
      case .development: "api.sandbox.push.apple.com"
      case .production: "api.push.apple.com"
      }
    guard let url = URL(string: "https://\(host)/3/device/\(request.destination.token)") else {
      throw URLError(.badURL)
    }
    var urlRequest = URLRequest(url: url)
    urlRequest.httpMethod = "POST"
    urlRequest.httpBody = request.body
    urlRequest.allHTTPHeaderFields = [
      "authorization": "bearer \(try currentToken())",
      "apns-topic": RemoteApp.bundleId,
      "apns-push-type": "alert",
      "apns-priority": "10",
      "apns-expiration": "\(request.expiration)",
      "apns-collapse-id": request.collapseId,
    ]
    return urlRequest
  }

  private func currentToken() throws -> String {
    let now = clock.now()
    if let token, now < token.renewal { return token.text }
    let text = try key.token(teamId: teamId, issuedAt: date())
    token = (text, now + Self.tokenLifetime)
    return text
  }
}
