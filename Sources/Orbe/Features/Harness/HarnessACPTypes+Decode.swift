import Foundation

enum HarnessACPDecode {
  struct InitializeResult {
    let agentName: String
    let agentVersion: String
    let systemPromptDelivery: HarnessSystemPromptDelivery
    let supportsQuota: Bool
    let mcpCapabilities: HarnessACPMCPCapabilities
  }

  static func initializeResult(
    _ value: HarnessJSONValue,
    defaultName: String
  ) throws -> InitializeResult {
    guard let obj = value.objectValue else {
      throw HarnessACPError.invalidResponse(method: "initialize", detail: "オブジェクトではありません")
    }
    guard obj["protocolVersion"] == .int(1) else {
      throw HarnessACPError.unsupportedProtocolVersion(obj["protocolVersion"])
    }
    let capabilities = obj["agentCapabilities"]?.objectValue
    let sessionCaps = capabilities?["sessionCapabilities"]?.objectValue
    guard sessionCaps?["resume"]?.objectValue != nil else {
      throw HarnessACPError.unsupportedCapability(.resume)
    }
    let delivery: HarnessSystemPromptDelivery
    if sessionCaps?["systemPrompt"]?.objectValue != nil {
      delivery = .standard
    } else if capabilities?["_meta"]?["antigravity"]?["systemPrompt"]?["append"]?.boolValue
      == true
    {
      delivery = .antigravityMeta
    } else {
      throw HarnessACPError.unsupportedCapability(.systemPromptAppend)
    }
    let agentInfo = obj["agentInfo"]?.objectValue
    let name = agentInfo?["name"]?.stringValue ?? defaultName
    let version = agentInfo?["version"]?.stringValue ?? "不明"
    return InitializeResult(
      agentName: name,
      agentVersion: version,
      systemPromptDelivery: delivery,
      supportsQuota: capabilities?["quota"]?.objectValue != nil,
      mcpCapabilities: mcpCapabilities(capabilities?["mcpCapabilities"])
    )
  }

  private static func mcpCapabilities(_ value: HarnessJSONValue?) -> HarnessACPMCPCapabilities {
    HarnessACPMCPCapabilities(http: value?.objectValue?["http"] == .bool(true))
  }

  static func stopReason(_ value: HarnessJSONValue) throws -> HarnessACPStopReason {
    guard let raw = value["stopReason"]?.stringValue,
      let reason = HarnessACPStopReason(rawValue: raw)
    else {
      throw HarnessACPError.invalidResponse(
        method: "session/prompt",
        detail: "stopReason が不正です"
      )
    }
    return reason
  }

  static func configOptions(_ array: [HarnessJSONValue]) -> [HarnessACPConfigOption] {
    array.compactMap(decodeConfigOption)
  }

  private static func decodeConfigOption(_ value: HarnessJSONValue) -> HarnessACPConfigOption? {
    guard let obj = value.objectValue,
      obj["type"]?.stringValue == "select",
      let id = obj["id"]?.stringValue,
      let currentValue = obj["currentValue"]?.stringValue,
      let rawOptions = obj["options"]?.arrayValue
    else {
      return nil
    }
    let name = obj["name"]?.stringValue ?? id
    let category = obj["category"]?.stringValue
    let entries = selectOptions(rawOptions)
    var descriptions: [String: String] = [:]
    for entry in entries {
      guard let value = entry["value"]?.stringValue,
        let description = entry["description"]?.stringValue
      else { continue }
      let sanitized = HarnessTextSanitizer.sanitizeTitle(description)
      if !sanitized.isEmpty { descriptions[value] = sanitized }
    }
    return HarnessACPConfigOption(
      id: id,
      name: name,
      category: category,
      currentValue: currentValue,
      options: entries.compactMap(decodeSelectOption),
      descriptions: descriptions
    )
  }

  static func selectOptions(_ array: [HarnessJSONValue]) -> [HarnessJSONValue] {
    array.flatMap { $0["options"]?.arrayValue ?? [$0] }
  }

  private static func decodeSelectOption(_ value: HarnessJSONValue) -> HarnessACPSelectOption? {
    guard let obj = value.objectValue,
      let optionValue = obj["value"]?.stringValue,
      let name = obj["name"]?.stringValue
    else {
      return nil
    }
    return HarnessACPSelectOption(value: optionValue, name: name)
  }

  static let maxAvailableCommands = 500
  static let maxAvailableCommandNameScalars = 128

  static func availableCommands(_ array: [HarnessJSONValue]) -> [HarnessACPAvailableCommand] {
    array.prefix(maxAvailableCommands).compactMap(decodeAvailableCommand)
  }

  private static func decodeAvailableCommand(
    _ value: HarnessJSONValue
  ) -> HarnessACPAvailableCommand? {
    guard let obj = value.objectValue,
      let name = obj["name"]?.stringValue, isSelectableCommandName(name),
      let description = obj["description"]?.stringValue
    else {
      return nil
    }
    return HarnessACPAvailableCommand(
      name: name, description: HarnessTextSanitizer.sanitizeTitle(description))
  }

  private static func isSelectableCommandName(_ name: String) -> Bool {
    let scalars = name.unicodeScalars
    guard !scalars.isEmpty, scalars.count <= maxAvailableCommandNameScalars else { return false }
    return !scalars.contains {
      $0.properties.isWhitespace
        || HarnessTextSanitizer.isHiddenOrSpoofingScalar($0, mode: .singleLineCommand)
    }
  }

  static func sessionUpdate(_ params: HarnessJSONValue?) -> HarnessACPSessionUpdate? {
    guard let update = params?["update"]?.objectValue,
      let kind = update["sessionUpdate"]?.stringValue
    else {
      return nil
    }
    switch kind {
    case "agent_message_chunk":
      return textContent(update["content"]).map(HarnessACPSessionUpdate.agentMessageChunk)
    case "agent_thought_chunk":
      return textContent(update["content"]).map(HarnessACPSessionUpdate.agentThoughtChunk)
    case "tool_call":
      return toolCallInfo(update).map(HarnessACPSessionUpdate.toolCall)
    case "tool_call_update":
      return toolCallInfo(update).map(HarnessACPSessionUpdate.toolCallUpdate)
    case "config_option_update":
      guard let raw = update["configOptions"]?.arrayValue else { return nil }
      return .configOptionUpdate(configOptions(raw))
    case "available_commands_update":
      guard let raw = update["availableCommands"]?.arrayValue else { return nil }
      return .availableCommandsUpdate(availableCommands(raw))
    case "usage_update":
      return usageUpdate(update).map(HarnessACPSessionUpdate.usageUpdate)
    default:
      return nil
    }
  }

  private static func textContent(_ value: HarnessJSONValue?) -> String? {
    guard let obj = value?.objectValue,
      obj["type"]?.stringValue == "text",
      let text = obj["text"]?.stringValue
    else {
      return nil
    }
    return text
  }

  static func toolCallInfo(_ obj: [String: HarnessJSONValue]) -> HarnessACPToolCallInfo? {
    guard let toolCallId = obj["toolCallId"]?.stringValue else { return nil }
    return HarnessACPToolCallInfo(
      toolCallId: toolCallId,
      title: nonEmptyString(obj["title"]),
      name: nonEmptyString(obj["name"]),
      kind: nonEmptyString(obj["kind"]),
      status: nonEmptyString(obj["status"]).map(HarnessACPToolStatus.init(acpValue:)),
      content: obj["content"]?.arrayValue.map(toolContents),
      rawInput: nonNull(obj["rawInput"]),
      rawOutput: nonNull(obj["rawOutput"]),
      meta: obj["_meta"]?.objectValue
    )
  }

  private static func nonEmptyString(_ value: HarnessJSONValue?) -> String? {
    guard let string = value?.stringValue, !string.isEmpty else { return nil }
    return string
  }

  private static func nonNull(_ value: HarnessJSONValue?) -> HarnessJSONValue? {
    guard let value, !value.isNull else { return nil }
    return value
  }

  static func toolContents(_ array: [HarnessJSONValue]) -> [HarnessACPToolContent] {
    array.compactMap { item in
      guard let obj = item.objectValue, let type = obj["type"]?.stringValue else { return nil }
      switch type {
      case "diff":
        guard let path = obj["path"]?.stringValue,
          let newText = obj["newText"]?.stringValue
        else { return nil }
        return .diff(path: path, oldText: obj["oldText"]?.stringValue, newText: newText)
      case "content":
        return textContent(obj["content"]).map(HarnessACPToolContent.text)
      default:
        return nil
      }
    }
  }

  static func permissionRequest(_ params: HarnessJSONValue?) -> HarnessACPPermissionRequest? {
    guard let obj = params?.objectValue,
      let sessionId = obj["sessionId"]?.stringValue,
      let rawToolCall = obj["toolCall"]?.objectValue,
      let toolCall = toolCallInfo(rawToolCall),
      let rawOptions = obj["options"]?.arrayValue
    else {
      return nil
    }
    let options = rawOptions.compactMap(decodePermissionOption)
    return HarnessACPPermissionRequest(
      sessionId: sessionId,
      toolCall: toolCall,
      options: options,
      meta: obj["_meta"]?.objectValue
    )
  }

  private static func decodePermissionOption(
    _ value: HarnessJSONValue
  ) -> HarnessACPPermissionOption? {
    guard let obj = value.objectValue,
      let optionId = obj["optionId"]?.stringValue,
      let name = obj["name"]?.stringValue,
      let kind = obj["kind"]?.stringValue
    else {
      return nil
    }
    return HarnessACPPermissionOption(
      optionId: optionId,
      name: name,
      kind: HarnessACPPermissionOptionKind(acpValue: kind)
    )
  }
}
