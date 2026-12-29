import Carbon.HIToolbox
import GhosttyKit

enum IdGen {
  nonisolated(unsafe) private static var counter = 0
  static func next() -> Int {
    counter += 1
    return counter
  }
}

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
  struct NamedKey {
    let keycode: UInt32
    let text: String?
    let unshiftedCodepoint: UInt32

    init(_ keycode: Int, text: String? = nil, unshiftedCodepoint: UInt32 = 0) {
      self.keycode = UInt32(keycode)
      self.text = text
      self.unshiftedCodepoint = unshiftedCodepoint
    }
  }

  static let namedKeys: [String: NamedKey] = [
    "enter": NamedKey(kVK_Return), "return": NamedKey(kVK_Return),
    "tab": NamedKey(kVK_Tab),
    "escape": NamedKey(kVK_Escape), "esc": NamedKey(kVK_Escape),
    "space": NamedKey(kVK_Space, text: " ", unshiftedCodepoint: 0x20),
    "backspace": NamedKey(kVK_Delete), "delete": NamedKey(kVK_ForwardDelete),
    "up": NamedKey(kVK_UpArrow), "down": NamedKey(kVK_DownArrow),
    "left": NamedKey(kVK_LeftArrow), "right": NamedKey(kVK_RightArrow),
    "home": NamedKey(kVK_Home), "end": NamedKey(kVK_End),
    "pageup": NamedKey(kVK_PageUp), "pagedown": NamedKey(kVK_PageDown),
  ]

  static let enter = input(for: NamedKey(kVK_Return), mods: 0)

  private static func input(for named: NamedKey, mods: UInt32) -> SurfaceKeyInput {
    SurfaceKeyInput(
      keycode: named.keycode, text: named.text, unshiftedCodepoint: named.unshiftedCodepoint,
      mods: ghostty_input_mods_e(rawValue: mods), consumedMods: ghostty_input_mods_e(rawValue: 0))
  }

  private static let modTokens: [String: ghostty_input_mods_e] = [
    "ctrl": GHOSTTY_MODS_CTRL, "control": GHOSTTY_MODS_CTRL,
    "alt": GHOSTTY_MODS_ALT, "opt": GHOSTTY_MODS_ALT, "option": GHOSTTY_MODS_ALT,
    "meta": GHOSTTY_MODS_ALT,
    "shift": GHOSTTY_MODS_SHIFT,
    "cmd": GHOSTTY_MODS_SUPER, "super": GHOSTTY_MODS_SUPER,
  ]

  static func parse(_ spec: String) -> SurfaceKeyInput? {
    let parts = spec.lowercased().split(separator: "+").map(String.init)
    guard let base = parts.last, !base.isEmpty else { return nil }
    var mods: UInt32 = 0
    for token in parts.dropLast() {
      guard let m = modTokens[token] else { return nil }
      mods |= m.rawValue
    }

    if let named = namedKeys[base] { return input(for: named, mods: mods) }

    guard base.unicodeScalars.count == 1, let scalar = base.unicodeScalars.first,
      SurfaceKeyInput.textCarriesToKey(base),
      mods & GHOSTTY_MODS_SUPER.rawValue == 0
    else { return nil }
    var text = base
    var consumed: UInt32 = 0
    if mods & GHOSTTY_MODS_SHIFT.rawValue != 0 {
      let upper = base.uppercased()
      if upper.unicodeScalars.count == 1, upper != base {
        text = upper
        consumed = GHOSTTY_MODS_SHIFT.rawValue
      }
    }
    return SurfaceKeyInput(
      keycode: SurfaceKeyInput.noKeycode, text: text, unshiftedCodepoint: scalar.value,
      mods: ghostty_input_mods_e(rawValue: mods),
      consumedMods: ghostty_input_mods_e(rawValue: consumed))
  }
}
