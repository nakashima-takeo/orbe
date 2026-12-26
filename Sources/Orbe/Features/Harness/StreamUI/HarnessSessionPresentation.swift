import SwiftUI

enum HarnessSessionPresentation {
  static func nonRootDisplayName(id: String, role: String?) -> String {
    if let role = HarnessTextSanitizer.sanitizeOptionalTitle(role), !role.isEmpty {
      return role
    }
    return id
  }

  static func shortName(
    id: String,
    isRoot: Bool,
    role: String?,
    localization: LocalizationStore
  ) -> String {
    if isRoot { return localization.string(.harnessBreadcrumbRootLabel) }
    return nonRootDisplayName(id: id, role: role)
  }

  static func disambiguationIds(
    for sessions: [HarnessStreamSessionSummary]
  ) -> [String: String] {
    var resolved: [(id: String, name: String)] = []
    var counts: [String: Int] = [:]
    for session in sessions where !session.isRoot {
      let name = nonRootDisplayName(id: session.id, role: session.role)
      resolved.append((session.id, name))
      counts[name, default: 0] += 1
    }
    var result: [String: String] = [:]
    for entry in resolved where (counts[entry.name] ?? 0) >= 2 && entry.name != entry.id {
      result[entry.id] = entry.id
    }
    return result
  }
}

struct HarnessModelPairParts: Equatable, Sendable {
  let model: String?
  let cli: String
  var effort: String?

  static func displayModelName(
    kind: HarnessAgentKind,
    model: String?,
    limit: Int = HarnessTextSanitizer.defaultTitleLimit
  ) -> String? {
    guard let safe = HarnessTextSanitizer.sanitizeOptionalTitle(model, limit: limit),
      !safe.isEmpty
    else { return nil }
    let prefix = "\(kind.rawValue)-"
    if safe.lowercased().hasPrefix(prefix) {
      let rest = String(safe.dropFirst(prefix.count))
      if !rest.isEmpty { return rest }
    }
    return safe
  }

  static func modelPair(
    kind: HarnessAgentKind,
    model: String?,
    unsetLabel: String? = nil,
    effort: String? = nil
  ) -> HarnessModelPairParts {
    HarnessModelPairParts(
      model: displayModelName(kind: kind, model: model) ?? unsetLabel,
      cli: kind.rawValue,
      effort: HarnessTextSanitizer.sanitizeOptionalTitle(effort).flatMap { $0.isEmpty ? nil : $0 })
  }

  var namedModel: String? {
    guard let model, !model.isEmpty else { return nil }
    return model
  }

  var cliLabel: String {
    namedModel == nil ? cli : "(\(cli))"
  }

  var plainText: String {
    let pair = namedModel.map { "\($0) \(cliLabel)" } ?? cli
    return effort.map { "\(pair) · \($0)" } ?? pair
  }

  var shortDisplayLabel: String {
    namedModel ?? cli
  }
}

struct HarnessSessionStateGlyph: View {
  let state: HarnessSessionState
  let size: CGFloat

  var body: some View {
    switch state {
    case .connecting, .working, .waitingChild, .waitingParent, .waitingRecovery:
      StatusGlyphView(kind: .working, size: size)
    case .permission, .waitingUser:
      StatusGlyphView(kind: .waiting, size: size)
    case .done:
      StatusGlyphView(kind: .done, size: size)
    case .failed:
      MarkGlyph(kind: .failure, width: size, color: Color.theme.danger)
    case .cancelled:
      MarkGlyph(kind: .warning, width: size, color: Color.theme.conflict)
    case .idle:
      StatusGlyphView(kind: .idle, size: size)
    }
  }
}
