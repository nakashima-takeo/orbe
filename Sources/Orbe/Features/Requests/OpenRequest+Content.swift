import Foundation
import OrbeRemoteWire
import OrbeTerminalWire

extension OpenRequest {
  func content(localization: LocalizationStore) -> RemoteRequestContent? {
    switch source {
    case .harness(let inquiry, _):
      let choices = self.choices.map { RemoteRequestContent.Choice($0, localization) }
      return switch inquiry.kind {
      case .question(let questions):
        RemoteRequestContent(
          requestId: id,
          questions: questions.enumerated().map { RemoteRequestContent.Question($1, at: $0) },
          choices: choices)
      case .permission(let permission):
        RemoteRequestContent(
          requestId: id, permissionTitle: permission.title,
          materials: permission.materials.remoteMaterials,
          omittedMaterials: permission.materials.omittedCount, choices: choices)
      }
    case .terminal(_, let questions):
      guard !questions.isEmpty else { return nil }
      return RemoteRequestContent(
        requestId: id,
        questions: questions.enumerated().map { RemoteRequestContent.Question($1, at: $0) },
        choices: [])
    }
  }
}

extension RemoteRequestContent.Question {
  fileprivate init(_ question: HarnessUserQuestion, at index: Int) {
    let displayed = question.displayedQuestion
    self.init(
      questionId: String(index),
      header: HarnessTextSanitizer.sanitizeOptionalTitle(question.header),
      question: displayed.truncated ? displayed.text + "…" : displayed.text,
      multiSelect: question.multiSelect, freeText: true,
      options: question.options.enumerated().map { RemoteRequestContent.Option($1, at: $0) })
  }

  fileprivate init(_ question: AgentHookReport.Question, at index: Int) {
    self.init(
      questionId: String(index), header: nil,
      question: HarnessTextSanitizer.sanitizeOutput(question.question),
      multiSelect: question.multiSelect, freeText: false,
      options: question.options.enumerated().map { index, label in
        RemoteRequestContent.Option(
          optionId: String(index),
          label: HarnessTextSanitizer.sanitizeTitle(label, limit: .max), description: nil)
      })
  }
}

extension RemoteRequestContent.Option {
  private static let textLimit = 1_000

  fileprivate init(_ option: HarnessUserQuestionOption, at index: Int) {
    let description = HarnessTextSanitizer.sanitizeOutput(option.description)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    self.init(
      optionId: String(index),
      label: Self.clipped(HarnessTextSanitizer.sanitizeTitle(option.label, limit: .max)),
      description: description.isEmpty ? nil : Self.clipped(description))
  }

  private static func clipped(_ text: String) -> String {
    let scalars = text.unicodeScalars
    guard scalars.count > textLimit else { return text }
    return String(scalars.prefix(textLimit - 1)) + "…"
  }
}

extension RemoteRequestContent.Choice {
  fileprivate init(_ choice: OpenRequest.Choice, _ localization: LocalizationStore) {
    switch choice {
    case .cli(let option):
      self.init(optionId: choice.id, label: option.name, kind: option.kind.remoteName)
    case .interrupt:
      self.init(
        optionId: choice.id, label: localization.string(.harnessInquiryInterrupt),
        kind: "interrupt")
    }
  }
}

extension HarnessACPPermissionOptionKind {
  fileprivate var remoteName: String {
    switch self {
    case .allowOnce: "allow_once"
    case .allowAlways: "allow_always"
    case .rejectOnce, .rejectAlways: "reject"
    case .unknown: "other"
    }
  }
}

extension HarnessPermissionMaterials {
  fileprivate var remoteMaterials: [RemoteRequestContent.Material] {
    let arguments = self.arguments.map { RemoteRequestContent.Material(kind: "arguments", $0) }
    return items.map(RemoteRequestContent.Material.init(_:)) + [arguments].compactMap(\.self)
  }
}

extension RemoteRequestContent.Material {
  fileprivate init(_ material: HarnessPermissionMaterial) {
    switch material {
    case .command(let command): self.init(kind: "command", command)
    case .text(let text): self.init(kind: "text", text)
    case .diff(let diff):
      let result = diff.result.isInputTooLarge ? nil : diff.result
      self.init(
        diffOf: diff.path, added: result?.addedCount, removed: result?.removedCount,
        rows: result?.rows.map(RemoteRequestContent.Row.init(_:)), truncated: diff.isTruncated)
    }
  }

  fileprivate init(kind: String, _ text: HarnessPermissionText) {
    self.init(kind: kind, text: text.text, truncated: text.isTruncated)
  }
}

extension RemoteRequestContent.Row {
  fileprivate init(_ row: HarnessDiffRow) {
    switch row {
    case .context(_, let text): self.init(kind: "context", text: text)
    case .added(_, let text): self.init(kind: "added", text: text)
    case .removed(_, let text): self.init(kind: "removed", text: text)
    case .hunkSeparator(let skippedLines): self.init(skippedLines: skippedLines)
    }
  }
}
