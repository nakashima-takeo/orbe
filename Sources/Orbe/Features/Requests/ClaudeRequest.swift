import Foundation
import OrbeTerminalWire

enum ClaudeRequestKind: String {
  case permission, question, plan

  init(toolName: String) {
    self =
      switch toolName {
      case "AskUserQuestion": .question
      case "ExitPlanMode": .plan
      default: .permission
      }
  }
}

extension AgentRequestReport.Request {
  var kind: ClaudeRequestKind { ClaudeRequestKind(toolName: toolName) }

  var headingText: String {
    let text: String? =
      switch toolName {
      case "AskUserQuestion", "Read", "Edit", "Write", "NotebookEdit", "WebFetch": subject
      case "Bash", "Monitor": subject?.firstFilledLine
      case "ExitPlanMode":
        subject?.firstFilledLine.map { String($0.drop { $0 == "#" }) }
      default: nil
      }
    return text ?? toolName
  }

  // 見出しだけでは、読むのか書くのかが分からない。
  var headingNeedsToolName: Bool {
    kind == .permission && toolName != "Bash" && headingText != toolName
  }
}

extension String {
  fileprivate var firstFilledLine: String? {
    split(whereSeparator: \.isNewline).first { !$0.allSatisfy(\.isWhitespace) }.map(String.init)
  }
}

// claude がフックに渡した、確認の中身。
struct ClaudeRequest: Sendable {
  enum Content: Sendable {
    case permission(ClaudePermissionUpdates?)
    case question([HarnessUserQuestion])
    case plan
  }

  let content: Content
  // cd は後のコマンドにも引き継がれるので、タブの作業フォルダーと違うことがある。
  let cwd: String?
  let toolInput: [String: HarnessJSONValue]
  let materials: HarnessPermissionMaterials
}

extension ClaudeRequest {
  init?(input: HarnessJSONValue, currentText: String?) {
    guard let toolName = input["tool_name"]?.stringValue,
      let toolInput = input["tool_input"]?.objectValue
    else { return nil }
    self.toolInput = toolInput
    cwd = input["cwd"]?.stringValue
    switch ClaudeRequestKind(toolName: toolName) {
    case .question:
      guard let questions = Self.questions(in: toolInput) else { return nil }
      content = .question(questions)
      materials = HarnessPermissionMaterials()
    case .plan:
      guard let plan = toolInput["plan"]?.stringValue else { return nil }
      content = .plan
      materials = HarnessPermissionMaterials(content: [.text(plan)], rawInput: .object(toolInput))
    case .permission:
      content = .permission(ClaudePermissionUpdates(input["permission_suggestions"]))
      materials = HarnessPermissionMaterials(
        command: ["Bash", "Monitor"].contains(toolName) ? toolInput["command"]?.stringValue : nil,
        content: [
          Self.option(of: toolName, toolInput),
          Self.material(of: toolName, toolInput, currentText: currentText),
        ].compactMap(\.self),
        rawInput: .object(toolInput))
    }
  }

  private static func questions(
    in toolInput: [String: HarnessJSONValue]
  ) -> [HarnessUserQuestion]? {
    guard let items = toolInput["questions"]?.arrayValue, !items.isEmpty else { return nil }
    let questions = items.compactMap(HarnessUserQuestion.init(claude:))
    return questions.count == items.count ? questions : nil
  }

  // 題名・コマンド・差分に表れない指定。
  private static func option(
    of toolName: String, _ toolInput: [String: HarnessJSONValue]
  ) -> HarnessACPToolContent? {
    switch toolName {
    case "Bash" where toolInput["dangerouslyDisableSandbox"]?.boolValue == true:
      return .text("dangerouslyDisableSandbox: true")
    case "Edit" where toolInput["replace_all"]?.boolValue == true:
      return .text("replace_all: true")
    case "NotebookEdit":
      guard let mode = toolInput["edit_mode"]?.stringValue, mode != "replace" else { return nil }
      return .text("edit_mode: \(mode)")
    default: return nil
    }
  }

  private static func material(
    of toolName: String, _ toolInput: [String: HarnessJSONValue], currentText: String?
  ) -> HarnessACPToolContent? {
    func text(_ key: String) -> String? { toolInput[key]?.stringValue }
    switch toolName {
    case "Bash", "Monitor": return text("description").map(HarnessACPToolContent.text)
    case "NotebookEdit": return text("new_source").map(HarnessACPToolContent.text)
    case "Edit":
      guard let path = text("file_path"), let old = text("old_string"),
        let new = text("new_string")
      else { return nil }
      return .diff(path: path, oldText: old, newText: new)
    case "Write":
      guard let path = text("file_path"), let currentText, let new = text("content") else {
        return nil
      }
      return .diff(path: path, oldText: currentText.isEmpty ? nil : currentText, newText: new)
    default: return nil
    }
  }
}

extension HarnessUserQuestion {
  // 答えは問いの本文で引くので、受け取った文字のまま持つ。
  fileprivate init?(claude value: HarnessJSONValue) {
    guard let question = value["question"]?.stringValue else { return nil }
    let options = value["options"]?.arrayValue ?? []
    let read = options.compactMap { option in
      option["label"]?.stringValue.map {
        HarnessUserQuestionOption(
          label: $0, description: option["description"]?.stringValue ?? "")
      }
    }
    guard read.count == options.count else { return nil }
    self.init(
      question: question, header: value["header"]?.stringValue ?? "", options: read,
      multiSelect: value["multiSelect"]?.boolValue ?? false)
  }
}
