import Foundation

enum GitHubFailure: Error, Equatable {
  case unauthenticated
  case rateLimited
  case unreachable
  case timedOut
  case reason(String)

  static func of(status: Int32, stderr: String, stdout: Data) -> GitHubFailure {
    if status == authenticationRequiredStatus
      || ["gh auth login", "HTTP 401"].contains(where: stderr.contains)
    {
      return .unauthenticated
    }
    if graphQLResponse(stdout)?.errors?.contains(where: { $0.type == "RATE_LIMITED" }) == true
      || stderr.range(of: "rate limit", options: .caseInsensitive) != nil
    {
      return .rateLimited
    }
    let unreachable = beforeConnecting + ["connection reset by peer"]
    if unreachable.contains(where: stderr.contains) { return .unreachable }
    return .reason(essentialReason(stderr))
  }

  static func provesUnapplied(status: Int32, stderr: String, stdout: Data) -> Bool {
    if status == authenticationRequiredStatus { return true }
    if beforeConnecting.contains(where: stderr.contains) { return true }
    if let response = graphQLResponse(stdout),
      response.errors?.contains(where: { $0.type != nil }) == true
    {
      return response.data?.values.allSatisfy(\.isNull) ?? true
    }
    return stderr.range(of: #"HTTP 4\d\d"#, options: .regularExpression) != nil
  }

  private static let authenticationRequiredStatus: Int32 = 4

  private static let beforeConnecting = [
    "error connecting to", "dial tcp", "TLS handshake timeout",
  ]

  private static func graphQLResponse(_ stdout: Data) -> ErrorsResponse? {
    try? JSONDecoder().decode(ErrorsResponse.self, from: stdout)
  }

  private static func essentialReason(_ stderr: String) -> String {
    let lines = stderr.split(whereSeparator: \.isNewline)
      .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    let reasons = lines.filter { line in
      ["gh:", "GraphQL:", "HTTP "].contains(where: line.hasPrefix)
    }
    return reasons.isEmpty ? lines.last ?? "" : reasons.joined(separator: "\n")
  }
}

private struct ErrorsResponse: Decodable {
  struct Error: Decodable { let type: String? }
  struct Field: Decodable {
    let isNull: Bool
    init(from decoder: Decoder) throws { isNull = try decoder.singleValueContainer().decodeNil() }
  }
  let errors: [Error]?
  let data: [String: Field]?
}
