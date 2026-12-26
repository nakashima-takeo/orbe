struct HarnessEffortOption: Codable, Equatable, Sendable {
  let value: String
  let detail: String?
}

struct HarnessEffortCandidates: Equatable, Sendable {
  let options: [HarnessEffortOption]
  let recommended: String?
}
