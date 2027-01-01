import OrbeTerminalCore

enum ControlEvent {
  case agentState(
    tabId: Int, state: String?, message: String?, sessionId: String?, failed: Bool = false)
  case title(tabId: Int, title: String)
  case pwd(tabId: Int, path: String?)
  case tabClosed(tabId: Int)

  static let kinds: Set<String> = ["agent_state", "title", "pwd", "tab_closed"]

  var kind: String {
    switch self {
    case .agentState: return "agent_state"
    case .title: return "title"
    case .pwd: return "pwd"
    case .tabClosed: return "tab_closed"
    }
  }

  var tabId: Int {
    switch self {
    case .agentState(let tabId, _, _, _, _), .title(let tabId, _), .pwd(let tabId, _),
      .tabClosed(let tabId):
      return tabId
    }
  }

  var value: String? {
    switch self {
    case .agentState(_, let state, _, _, _): return state ?? "clear"
    case .title(_, let title): return title
    case .pwd(_, let path): return path
    case .tabClosed: return nil
    }
  }

  func toDict() -> [String: Any] {
    var d: [String: Any] = ["kind": kind, "tabId": tabId]
    if let value { d["value"] = value }
    switch self {
    case .agentState(_, _, let message, let sessionId, let failed):
      if let message { d["message"] = message }
      if let sessionId { d["sessionId"] = sessionId }
      if failed { d["failed"] = true }
    case .title, .pwd, .tabClosed:
      break
    }
    return d
  }
}

extension ControlEvent {
  init?(_ event: TabEvent, tabId: Int, localization: LocalizationStore) {
    switch event {
    case .agentState(let status, let sessionId):
      self = .agentState(
        tabId: tabId, state: status?.state,
        message: status?.message?.resolve(with: localization), sessionId: sessionId,
        failed: status?.hasFailed == true)
    case .pwd(let path): self = .pwd(tabId: tabId, path: path)
    case .agentChanged, .needsAttention, .awaitsInstruction, .hookReported, .exchangesReported,
      .requestsEnded, .titleChanged, .identity, .closeRequested, .terminalStatusChanged,
      .cwdSynced, .connectionChanged:
      return nil
    }
  }
}

struct ControlEventRecord {
  let seq: Int
  let event: ControlEvent

  func toDict() -> [String: Any] {
    var d = event.toDict()
    d["seq"] = seq
    return d
  }
}

enum WaitTimeout {
  static let maxMs = 86_400_000
  static let eventDefaultMs = 30_000
  static let promptDefaultMs = 3_600_000
  static let launchDefaultMs = 30_000

  static func parse(_ params: ControlParams, default defaultMs: Int) throws(ControlError) -> Int {
    guard let ms = try params.optionalInt("timeoutMs") else { return defaultMs }
    guard ms > 0, ms <= maxMs else { throw params.invalid("timeoutMs") }
    return ms
  }
}

enum ControlKey {
  static let namedKeys: [String: TerminalKeyPress.NamedKey] = [
    "enter": .enter, "return": .enter, "tab": .tab, "escape": .escape, "esc": .escape,
    "space": .space, "backspace": .backspace, "delete": .delete,
    "up": .up, "down": .down, "left": .left, "right": .right,
    "home": .home, "end": .end, "pageup": .pageUp, "pagedown": .pageDown,
  ]

  static let enter = TerminalKeyPress(.named(.enter))

  private static let modifiers: [String: TerminalKeyPress.Modifiers] = [
    "ctrl": .control, "control": .control,
    "alt": .alt, "opt": .alt, "option": .alt, "meta": .alt,
    "shift": .shift,
    "cmd": .command, "super": .command,
  ]

  static func parse(_ spec: String) -> TerminalKeyPress? {
    let parts = spec.lowercased().split(separator: "+").map(String.init)
    guard let base = parts.last, !base.isEmpty else { return nil }
    var modifiers: TerminalKeyPress.Modifiers = []
    for token in parts.dropLast() {
      guard let modifier = Self.modifiers[token] else { return nil }
      modifiers.insert(modifier)
    }

    if let named = namedKeys[base] { return TerminalKeyPress(.named(named), modifiers: modifiers) }

    guard base.unicodeScalars.count == 1, let character = base.unicodeScalars.first,
      SurfaceKeyInput.textCarriesToKey(base), !modifiers.contains(.command)
    else { return nil }
    return TerminalKeyPress(.character(character), modifiers: modifiers)
  }
}
