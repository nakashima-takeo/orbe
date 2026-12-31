import Foundation

public struct RemoteRequest: Codable, Equatable, Identifiable, Sendable {
  public let requestId: String
  public let tabId: Int?
  public let job: Job?
  public let background: Background?
  public let agent: String
  public let kind: String?
  public let heading: String?
  public let raisedAt: RemoteTimestamp
  public let answerable: Bool
  public let reason: String?

  public var id: String { requestId }

  public init(
    requestId: String, tabId: Int?, job: Job?, background: Background? = nil, agent: String,
    kind: String?, heading: String?, raisedAt: RemoteTimestamp, answerable: Bool, reason: String?
  ) {
    self.requestId = requestId
    self.tabId = tabId
    self.job = job
    self.background = background
    self.agent = agent
    self.kind = kind
    self.heading = heading
    self.raisedAt = raisedAt
    self.answerable = answerable
    self.reason = reason
  }

  public struct Job: Codable, Equatable, Sendable {
    public let workspaceId: UUID
    public let jobId: String
    public let name: String
    public let runId: UUID

    public init(workspaceId: UUID, jobId: String, name: String, runId: UUID) {
      self.workspaceId = workspaceId
      self.jobId = jobId
      self.name = name
      self.runId = runId
    }
  }

  public struct Background: Codable, Equatable, Sendable {
    public let cwd: String

    public init(cwd: String) {
      self.cwd = cwd
    }
  }
}
