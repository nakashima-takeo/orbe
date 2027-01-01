import Foundation

public struct StartSourcesRequest: Codable, Equatable, Sendable {
  public var workspaceId: UUID
  public var refresh: Bool?

  public init(workspaceId: UUID, refresh: Bool? = nil) {
    self.workspaceId = workspaceId
    self.refresh = refresh
  }
}

public struct StartSources: Codable, Equatable, Sendable {
  public var newBranch: NewBranch?
  public var branches: Candidates<Branch>
  public var issues: Candidates<Item>
  public var pullRequests: Candidates<Item>

  public init(
    newBranch: NewBranch? = nil, branches: Candidates<Branch> = .init(),
    issues: Candidates<Item> = .init(), pullRequests: Candidates<Item> = .init()
  ) {
    self.newBranch = newBranch
    self.branches = branches
    self.issues = issues
    self.pullRequests = pullRequests
  }

  public struct NewBranch: Codable, Equatable, Identifiable, Sendable {
    public var id: String

    public init(id: String) {
      self.id = id
    }
  }

  public struct Candidates<Candidate: Codable & Equatable & Sendable>: Codable, Equatable, Sendable
  {
    public var items: [Candidate]
    public var message: String?

    public init(items: [Candidate] = [], message: String? = nil) {
      self.items = items
      self.message = message
    }
  }

  public struct Branch: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var hasWorktree: Bool

    public init(id: String, title: String, hasWorktree: Bool) {
      self.id = id
      self.title = title
      self.hasWorktree = hasWorktree
    }
  }

  public struct Item: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var number: Int
    public var title: String
    public var hasWorktree: Bool
    public var prompt: String

    public init(id: String, number: Int, title: String, hasWorktree: Bool, prompt: String) {
      self.id = id
      self.number = number
      self.title = title
      self.hasWorktree = hasWorktree
      self.prompt = prompt
    }
  }
}
