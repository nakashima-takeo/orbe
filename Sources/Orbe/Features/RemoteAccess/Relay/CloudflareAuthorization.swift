import CryptoKit
import Foundation
import OrbeRemoteWire

struct CloudflareToken {
  let value: String
  let lifetime: TimeInterval
}

extension CloudflareToken: SecretHolding {}

struct CloudflareAuthorization {
  private struct Reply: Decodable {
    let accessToken: String?
    let expiresIn: TimeInterval?
    let error: String?
  }

  static let defaultLifetime: TimeInterval = 60 * 60

  let clientId: String
  let state = Data.remoteNonce().base64URL
  private let verifier = Data.remoteNonce().base64URL

  init(clientId: String) { self.clientId = clientId }

  func page(returningTo redirectURI: String) -> URL? {
    CloudflareTransport.Origin.dashboard.url(["oauth2", "auth"])?.appending(queryItems: [
      URLQueryItem(name: "response_type", value: "code"),
      URLQueryItem(name: "client_id", value: clientId),
      URLQueryItem(name: "redirect_uri", value: redirectURI),
      URLQueryItem(name: "scope", value: "workers-scripts.admin"),
      URLQueryItem(name: "state", value: state),
      URLQueryItem(
        name: "code_challenge", value: Data(SHA256.hash(data: Data(verifier.utf8))).base64URL),
      URLQueryItem(name: "code_challenge_method", value: "S256"),
    ])
  }

  static func code(in result: [URLQueryItem]) throws -> String {
    func value(_ name: String) -> String? { result.first { $0.name == name }?.value }
    if let error = value("error") {
      throw error == "access_denied" ? RelayFailure.authorizationDenied : rejection(error)
    }
    guard let code = value("code"), !code.isEmpty else { throw rejection(nil) }
    return code
  }

  func token(
    for code: String, returnedTo redirectURI: String, by send: CloudflareTransport.Send
  ) async throws -> CloudflareToken {
    let (status, body) = try await post(
      "token",
      [
        "grant_type": "authorization_code", "code": code, "redirect_uri": redirectURI,
        "client_id": clientId, "code_verifier": verifier,
      ], by: send)
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    let reply = try? decoder.decode(Reply.self, from: body)
    guard status == 200 else { throw Self.rejection(reply?.error, status: status) }
    guard let token = reply?.accessToken else { throw CloudflareRejection.unexpectedResponse }
    return CloudflareToken(value: token, lifetime: reply?.expiresIn ?? Self.defaultLifetime)
  }

  func revoke(_ token: CloudflareToken, by send: CloudflareTransport.Send) async throws {
    let form = ["client_id": clientId, "token_type_hint": "access_token", "token": token.value]
    let status = try await post("revoke", form, by: send).status
    guard status == 200 else { throw CloudflareRejection(status: status) }
  }

  // 応答の説明の文には、送った値が含まれうる。表示するのは、決まった形のエラーの名前だけ。
  private static func rejection(_ error: String?, status: Int? = nil) -> CloudflareRejection {
    let name = error.flatMap { $0.wholeMatch(of: #/[a-z_]{1,64}/#) == nil ? nil : $0 }
    return CloudflareRejection(
      status: status, code: name ?? (status == nil ? "unknown_error" : nil))
  }

  private func post(
    _ name: String, _ form: [String: String], by send: CloudflareTransport.Send
  ) async throws -> (status: Int, body: Data) {
    guard let url = CloudflareTransport.Origin.dashboard.url(["oauth2", name]) else {
      throw URLError(.badURL)
    }
    let plain = CharacterSet(
      charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
    request.httpBody = Data(
      form.map { "\($0)=\($1.addingPercentEncoding(withAllowedCharacters: plain) ?? "")" }
        .joined(separator: "&").utf8)
    let (body, response) = try await send(request)
    return ((response as? HTTPURLResponse)?.statusCode ?? 0, body)
  }
}

extension CloudflareAuthorization: SecretHolding {}
