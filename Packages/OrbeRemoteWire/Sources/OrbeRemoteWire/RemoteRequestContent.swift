import Foundation

public struct RemoteRequestContent: Codable, Equatable, Sendable {
  public let requestId: String
  public let kind: String
  public let questions: [Question]?
  public let title: String?
  public let materials: [Material]?
  public let omittedMaterials: Int?
  public let choices: [Choice]

  public init(requestId: String, questions: [Question], choices: [Choice]) {
    self.requestId = requestId
    kind = "question"
    self.questions = questions
    title = nil
    materials = nil
    omittedMaterials = nil
    self.choices = choices
  }

  public init(
    requestId: String, permissionTitle: String, materials: [Material], omittedMaterials: Int,
    choices: [Choice]
  ) {
    self.requestId = requestId
    kind = "permission"
    questions = nil
    title = permissionTitle
    self.materials = materials
    self.omittedMaterials = omittedMaterials
    self.choices = choices
  }

  public struct Question: Codable, Equatable, Sendable {
    public let questionId: String
    public let header: String?
    public let question: String
    public let multiSelect: Bool
    public let freeText: Bool
    public let options: [Option]

    public init(
      questionId: String, header: String?, question: String, multiSelect: Bool, freeText: Bool,
      options: [Option]
    ) {
      self.questionId = questionId
      self.header = header
      self.question = question
      self.multiSelect = multiSelect
      self.freeText = freeText
      self.options = options
    }
  }

  public struct Option: Codable, Equatable, Sendable {
    public let optionId: String
    public let label: String
    public let description: String?

    public init(optionId: String, label: String, description: String?) {
      self.optionId = optionId
      self.label = label
      self.description = description
    }
  }

  public struct Choice: Codable, Equatable, Sendable {
    public let optionId: String
    public let label: String
    public let kind: String

    public init(optionId: String, label: String, kind: String) {
      self.optionId = optionId
      self.label = label
      self.kind = kind
    }
  }

  public struct Material: Codable, Equatable, Sendable {
    public let kind: String
    public let text: String?
    public let path: String?
    public let added: Int?
    public let removed: Int?
    public let rows: [Row]?
    public let truncated: Bool

    public init(kind: String, text: String, truncated: Bool) {
      self.kind = kind
      self.text = text
      path = nil
      added = nil
      removed = nil
      rows = nil
      self.truncated = truncated
    }

    public init(diffOf path: String, added: Int?, removed: Int?, rows: [Row]?, truncated: Bool) {
      kind = "diff"
      text = nil
      self.path = path
      self.added = added
      self.removed = removed
      self.rows = rows
      self.truncated = truncated
    }
  }

  public struct Row: Codable, Equatable, Sendable {
    public let kind: String
    public let text: String?
    public let lines: Int?

    public init(kind: String, text: String) {
      self.kind = kind
      self.text = text
      lines = nil
    }

    public init(skippedLines: Int) {
      kind = "skipped"
      text = nil
      lines = skippedLines
    }
  }
}
