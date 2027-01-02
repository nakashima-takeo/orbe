import Foundation

struct CloudflareAPI {
  private struct Reply<Result: Decodable>: Decodable {
    let result: Result
  }

  private struct Problem: Decodable {
    let code: Int
    let message: String?
  }

  private struct Verdict: Decodable {
    let success: Bool?
    let errors: [Problem]?
  }

  private struct Subdomain: Codable {
    let subdomain: String
  }

  private struct Exposure: Encodable {
    let enabled = true
    let previewsEnabled = false
  }

  private static let missingCode = "10007"

  let token: CloudflareToken
  let send: CloudflareTransport.Send

  func accounts() async throws -> [RelayInstallation.Account] {
    let found: [RelayInstallation.Account] = try await read(
      ["accounts"], query: [URLQueryItem(name: "per_page", value: "50")])
    return found.map { .init(id: $0.id, name: TextSanitizer.sanitizeTitle($0.name)) }
  }

  func subdomain(of account: RelayInstallation.Account) async throws -> String? {
    do {
      let found: Subdomain = try await read(path(account, "subdomain"))
      return found.subdomain
    } catch let rejection as CloudflareRejection where rejection.code == Self.missingCode {
      return nil
    }
  }

  func createSubdomain(_ name: String, in account: RelayInstallation.Account) async throws {
    try await write("PUT", path(account, "subdomain"), Subdomain(subdomain: name))
  }

  func hasWorker(_ name: String, in account: RelayInstallation.Account) async throws -> Bool {
    try await exists { try await call("GET", path(account, "scripts", name, "settings")) }
  }

  func putWorker(
    _ name: String, _ upload: RelayProgram.Upload, in account: RelayInstallation.Account
  ) async throws {
    _ = try await call(
      "PUT", path(account, "scripts", name), body: (upload.contentType, upload.body))
  }

  func exposeWorker(_ name: String, in account: RelayInstallation.Account) async throws {
    try await write("POST", path(account, "scripts", name, "subdomain"), Exposure())
  }

  @discardableResult
  func deleteWorker(_ name: String, in account: RelayInstallation.Account) async throws -> Bool {
    try await exists { try await call("DELETE", path(account, "scripts", name)) }
  }

  private func path(_ account: RelayInstallation.Account, _ rest: String...) -> [String] {
    ["accounts", account.id, "workers"] + rest
  }

  private func exists(_ request: () async throws -> Data) async throws -> Bool {
    do {
      _ = try await request()
      return true
    } catch let rejection as CloudflareRejection
      where rejection.status == 404 && rejection.code == Self.missingCode
    {
      return false
    }
  }

  private func read<Result: Decodable>(
    _ path: [String], query: [URLQueryItem] = []
  ) async throws -> Result {
    let body = try await call("GET", path, query: query)
    guard let reply = try? JSONDecoder().decode(Reply<Result>.self, from: body) else {
      throw CloudflareRejection.unexpectedResponse
    }
    return reply.result
  }

  private func write(_ method: String, _ path: [String], _ value: some Encodable) async throws {
    let encoder = JSONEncoder()
    encoder.keyEncodingStrategy = .convertToSnakeCase
    _ = try await call(method, path, body: ("application/json", try encoder.encode(value)))
  }

  private func call(
    _ method: String, _ path: [String], query: [URLQueryItem] = [],
    body: (type: String, content: Data)? = nil
  ) async throws -> Data {
    guard let url = CloudflareTransport.Origin.api.url(path) else { throw URLError(.badURL) }
    var request = URLRequest(url: query.isEmpty ? url : url.appending(queryItems: query))
    request.httpMethod = method
    request.httpBody = body?.content
    request.setValue(body?.type, forHTTPHeaderField: "Content-Type")
    request.setValue("Bearer \(token.value)", forHTTPHeaderField: "Authorization")
    let (reply, response) = try await send(request)
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    let verdict = try? JSONDecoder().decode(Verdict.self, from: reply)
    guard (200..<300).contains(status), verdict?.success != false else {
      let problem = verdict?.errors?.first
      throw CloudflareRejection(
        status: status, code: problem.map { "\($0.code)" },
        message: TextSanitizer.sanitizeOptionalTitle(problem?.message))
    }
    return reply
  }
}
