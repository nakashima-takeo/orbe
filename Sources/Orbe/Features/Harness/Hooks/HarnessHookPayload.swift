import Foundation

/// フックの標準入力（UTF-8 の JSON オブジェクト 1 つ）の構築と、`PermissionRequest` の標準出力の解釈。
enum HarnessHookPayload {
  /// 標準入力の上限。超える場合は JSON として有効なまま、イベントごとに決まった項目を順に切り詰める。
  static let maxStdinBytes = 1_048_576

  private static let decisionKeys: Set<String> = ["decision", "reason"]
  private static let jsonWhitespace: Set<UInt8> = [0x20, 0x09, 0x0A, 0x0D]

  static func stdin(
    for notification: HarnessHookNotification, context: HarnessHookSessionContext,
    maxBytes: Int = maxStdinBytes
  ) -> Data {
    var object = common(notification.event, context: context)
    switch notification {
    case .sessionStart(let resumed):
      object["resumed"] = .bool(resumed)
    case .userPromptSubmit(let prompt, let skill):
      object["prompt"] = .string(prompt)
      if let skill { object["skill"] = .string(skill) }
      return shortening(&object, text: prompt, key: "prompt", maxBytes: maxBytes)
    case .postToolUse(let tool, let status, let result):
      merge(tool, into: &object)
      object["status"] = .string(status.rawValue)
      object["tool_result"] = result.raw ?? .null
      if let output = result.output {
        object["tool_output"] = .string(output)
        _ = shortening(&object, text: output, key: "tool_output", maxBytes: maxBytes)
      }
      return truncating(object, replacing: ["tool_result", "tool_input"], maxBytes: maxBytes)
    case .stop:
      break
    case .sessionEnd(let reason):
      object["reason"] = .string(reason.rawValue)
    }
    return encode(object)
  }

  static func stdin(
    forPermission payload: HarnessHookPermissionPayload, context: HarnessHookSessionContext,
    maxBytes: Int = maxStdinBytes
  ) -> Data {
    var object = common(.permissionRequest, context: context)
    merge(payload.tool, into: &object)
    object["options"] = .array(
      payload.options.map {
        .object([
          "option_id": .string($0.optionId), "name": .string($0.name),
          "kind": .string(optionKind($0.kind)),
        ])
      })
    return truncating(object, replacing: ["tool_input"], maxBytes: maxBytes)
  }

  static func permissionOutput(from outcome: BackgroundProcess.Outcome)
    -> HarnessHookPermissionOutput
  {
    if let exit = outcome.leaderExit {
      let output = permissionOutput(exit.ending, exit.stdout)
      if case .decided = output { return output }
    }
    return permissionOutput(outcome.ending, outcome.stdout)
  }

  /// 終了コード 0 の `{"decision": "allow" | "deny" | "ask", "reason": "..."}` だけを裁定として読む。起動失敗・
  /// 時間切れ・出力上限超過・非ゼロ終了・空出力は意見なし、形式に合わない出力は不正出力として意見なし。
  private static func permissionOutput(
    _ ending: BackgroundProcess.Ending, _ stdout: BackgroundProcess.Captured
  ) -> HarnessHookPermissionOutput {
    guard ending == .exited(0), !stdout.truncated else { return .noOpinion }
    let data = stdout.data
    guard !data.allSatisfy(jsonWhitespace.contains) else { return .noOpinion }
    guard String(validating: data, as: UTF8.self) != nil,
      let object = HarnessJSONValue.parse(line: data)?.objectValue,
      Set(object.keys).isSubset(of: decisionKeys),
      let decision = object["decision"]?.stringValue,
      object["reason"].map({ $0.stringValue != nil }) ?? true
    else { return .malformed }
    let reason = object["reason"]?.stringValue
    switch decision {
    case "allow": return .decided(.allow, reason: reason)
    case "deny": return .decided(.deny, reason: reason)
    case "ask": return .decided(.delegate, reason: reason)
    default: return .malformed
    }
  }

  private static func common(
    _ event: HarnessHookEvent, context: HarnessHookSessionContext
  ) -> [String: HarnessJSONValue] {
    var object: [String: HarnessJSONValue] = [
      "hook_event_name": .string(event.rawValue),
      "session_id": .string("\(context.conversationId):\(context.sessionId)"),
      "conversation_id": .string(context.conversationId),
      "cwd": .string(context.cwd),
      "cli": .string(context.kind.rawValue),
      "is_root": .bool(context.isRoot),
    ]
    if let role = context.role { object["role"] = .string(role) }
    return object
  }

  private static func merge(
    _ tool: HarnessHookToolPayload, into object: inout [String: HarnessJSONValue]
  ) {
    object["tool_use_id"] = .string(tool.toolUseId)
    object["tool_name"] = .string(tool.toolName)
    object["tool_title"] = .string(tool.toolTitle)
    if let kind = tool.toolKind { object["tool_kind"] = .string(kind) }
    object["tool_input"] = tool.toolInput ?? .null
  }

  private static func optionKind(_ kind: HarnessACPPermissionOptionKind) -> String {
    switch kind {
    case .allowOnce: "allow_once"
    case .allowAlways: "allow_always"
    case .rejectOnce: "reject_once"
    case .rejectAlways: "reject_always"
    case .unknown(let raw): raw
    }
  }

  /// `keys` の順に、値を元の大きさだけを示すオブジェクトへ置き換えていく。
  private static func truncating(
    _ object: [String: HarnessJSONValue], replacing keys: [String], maxBytes: Int
  ) -> Data {
    var current = object
    var data = encode(current)
    for key in keys where data.count > maxBytes {
      guard let value = current[key], !value.isNull else { continue }
      current[key] = .object([
        "truncated": .bool(true), "original_bytes": .int(Int64(encode(value).count)),
      ])
      data = encode(current)
    }
    return data
  }

  /// 上限を超えていれば、`key` の本文を UTF-8 の文字境界で短くしていき `<key>_truncated` を付ける。空まで短くしても
  /// 収まらなければ空のまま返す。
  private static func shortening(
    _ object: inout [String: HarnessJSONValue], text: String, key: String, maxBytes: Int
  ) -> Data {
    var data = encode(object)
    guard data.count > maxBytes else { return data }
    object[key + "_truncated"] = .bool(true)
    let scalars = Array(text.unicodeScalars)
    var kept = scalars.count
    var textBytes = text.utf8.count
    while kept > 0 {
      object[key] = .string(String(String.UnicodeScalarView(scalars[..<kept])))
      data = encode(object)
      guard data.count > maxBytes else { return data }
      let target = max(0, textBytes - (data.count - maxBytes))
      while kept > 0, textBytes > target {
        kept -= 1
        textBytes -= scalars[kept].utf8.count
      }
    }
    object[key] = .string("")
    return encode(object)
  }

  private static func encode(_ object: [String: HarnessJSONValue]) -> Data {
    encode(.object(object))
  }

  private static func encode(_ value: HarnessJSONValue) -> Data {
    let options: JSONSerialization.WritingOptions = [
      .sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed,
    ]
    return (try? JSONSerialization.data(withJSONObject: value.toFoundation(), options: options))
      ?? Data("{}".utf8)
  }
}
