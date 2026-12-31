import Foundation

struct HarnessCLICommand: Equatable, Sendable {
  let name: String
  let description: String
  let invocation: String
  let isHidden: Bool
}

struct HarnessSlashInput {
  let name: String
  private let tail: Substring

  init?(_ text: String) {
    let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard input.first == "/" else { return nil }
    let body = input.dropFirst()
    let name = body.prefix { !$0.isWhitespace }
    guard !name.isEmpty else { return nil }
    self.name = String(name)
    self.tail = body[name.endIndex...]
  }

  var argument: String? {
    let argument = tail.trimmingCharacters(in: .whitespacesAndNewlines)
    return argument.isEmpty ? nil : argument
  }

  func prompt(using commands: [HarnessCLICommand]) -> String {
    let invocation = commands.first { $0.name == name }?.invocation ?? "/\(name)"
    return invocation + tail
  }
}

extension HarnessDeliveredItem {
  var isCLICommandInput: Bool { kind == .human && HarnessSlashInput(shown) != nil }
}

extension HarnessDelivery {
  var cliCommandInput: HarnessSlashInput? {
    kind == .human && !escapesCommands ? HarnessSlashInput(text) : nil
  }

  var isUserInput: Bool {
    switch kind {
    case .human, .skill: true
    case .childDone, .childFailed, .childQuestion, .fromParent, .userAnswer, .notice: false
    }
  }

  func promptText(
    using commands: [HarnessCLICommand], mcpNames: HarnessMCPConnectionNames
  ) -> String {
    HarnessMessages.explainingMCPServers(
      of: plugin, connectedAs: mcpNames,
      before: cliCommandInput?.prompt(using: commands) ?? text)
  }
}
