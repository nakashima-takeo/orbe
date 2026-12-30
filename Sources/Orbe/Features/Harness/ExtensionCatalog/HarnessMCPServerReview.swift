import Foundation

enum HarnessMCPServerReview {
  enum Transport {
    case stdio
    case http
  }

  case launchable(Transport, notes: [HarnessExtensionDiagnostic])
  case skipped([HarnessExtensionDiagnostic])
  case invalid([HarnessExtensionDiagnostic])

  static func review(_ object: [String: HarnessJSONValue]) -> Self {
    HarnessMCPServerReviewer(object).outcome
  }
}

private struct HarnessMCPServerReviewer {
  private enum Disposition {
    case used
    case ignored
    case unsupported
    case stopped
    case withoutEndpoint
    case unknown
    case malformed(HarnessExtensionDiagnostic)
  }

  private static let stdioKeys: Set<String> = ["command", "args", "env"]
  private static let httpKeys: Set<String> = ["url", "headers"]
  private static let ignoredKeys: Set<String> = [
    "description", "timeout", "alwaysAllow", "disabledTools", "autoApprove", "extensions",
    "alwaysLoad", "_meta", "note", "_note", "_comment",
  ]
  private static let unsupportedKeys: Set<String> = [
    "cwd", "envFile", "headersHelper", "oauth", "auth",
  ]

  private let transport: HarnessMCPServerReview.Transport?
  private var skipReasons: [HarnessExtensionDiagnostic] = []
  private var errors: [HarnessExtensionDiagnostic] = []
  private var notes: [HarnessExtensionDiagnostic] = []

  init(_ object: [String: HarnessJSONValue]) {
    switch Self.transport(object) {
    case .success(let transport):
      self.transport = transport
    case .failure(let diagnostic):
      transport = nil
      if diagnostic.severity == .error {
        errors.append(diagnostic)
      } else {
        skipReasons.append(diagnostic)
      }
    }
    for key in HarnessExtensionJSONDocument.sortedKeys(object) {
      guard let value = object[key] else { continue }
      review(key: key, value: value)
    }
  }

  var outcome: HarnessMCPServerReview {
    guard skipReasons.isEmpty else { return .skipped(skipReasons) }
    guard errors.isEmpty, let transport else { return .invalid(errors) }
    return .launchable(transport, notes: notes)
  }

  private mutating func review(key: String, value: HarnessJSONValue) {
    let label = HarnessExtensionDiagnostic.safeLabel(key)
    switch disposition(key: key, value: value) {
    case .used:
      reviewPlaceholders(key: key, value: value)
    case .ignored:
      HarnessExtensionDiagnostic.appendBounded(
        .note(.unsupportedMCPField(key), "キー「\(label)」は読み込みません。"), into: &notes)
    case .unsupported:
      HarnessExtensionDiagnostic.appendBounded(
        .warning(.unsupportedMCPField(key), "キー「\(label)」には対応していないため、起動しません。"),
        into: &skipReasons)
    case .stopped:
      HarnessExtensionDiagnostic.appendBounded(
        .note(.unsupportedMCPField(key), "キー「\(label)」で無効に設定されているため、起動しません。"),
        into: &skipReasons)
    case .withoutEndpoint:
      HarnessExtensionDiagnostic.appendBounded(
        .note(.emptyValue(key: key), "キー「\(label)」が空のため、起動しません。"), into: &skipReasons)
    case .unknown:
      HarnessExtensionDiagnostic.appendBounded(
        .warning(.unknownKey(key), "未定義のキー「\(label)」があるため、起動しません。"), into: &skipReasons)
    case .malformed(let diagnostic):
      HarnessExtensionDiagnostic.appendBounded(diagnostic, into: &errors)
    }
  }

  private func disposition(key: String, value: HarnessJSONValue) -> Disposition {
    switch key {
    case "type": return .used
    case "disabled": return Self.switchDisposition(key: key, value: value, stoppedWhen: true)
    case "enabled": return Self.switchDisposition(key: key, value: value, stoppedWhen: false)
    case "placement":
      return transport == .http && value == .string("server") ? .ignored : .unsupported
    case "url" where transport == .http && value == .string(""): return .withoutEndpoint
    case _ where usedKeys.contains(key): return .used
    case _ where Self.ignoredKeys.contains(key): return .ignored
    case _ where Self.unsupportedKeys.contains(key): return .unsupported
    default: return .unknown
    }
  }

  private var usedKeys: Set<String> {
    switch transport {
    case .stdio: Self.stdioKeys
    case .http: Self.httpKeys
    case nil: Self.stdioKeys.union(Self.httpKeys)
    }
  }

  private static func switchDisposition(
    key: String, value: HarnessJSONValue, stoppedWhen stopped: Bool
  ) -> Disposition {
    guard let flag = value.boolValue else {
      return .malformed(.error(.typeMismatch(key: key), "キー「\(key)」は真偽値である必要があります。"))
    }
    return flag == stopped ? .stopped : .used
  }

  private mutating func reviewPlaceholders(key: String, value: HarnessJSONValue) {
    let expandable = transport == .http ? [] : HarnessPluginRootVariable.allCases
    let entries = (value.objectValue ?? [:])
      .sorted { $0.key.utf8.lexicographicallyPrecedes($1.key.utf8) }
    let values = [value] + (value.arrayValue ?? []) + entries.map(\.value)
    let unresolvedKey = entries.lazy.compactMap {
      HarnessExtensionCommandResolver.unresolvedPlaceholder(in: $0.key, expanding: [])
    }.first
    let unresolvedValue = values.lazy.compactMap(\.stringValue).compactMap {
      HarnessExtensionCommandResolver.unresolvedPlaceholder(in: $0, expanding: expandable)
    }.first
    guard let unresolved = unresolvedKey ?? unresolvedValue else { return }
    let label = HarnessExtensionDiagnostic.safeLabel(unresolved)
    HarnessExtensionDiagnostic.appendBounded(
      .warning(
        .unsupportedPlaceholder(unresolved), "キー「\(key)」の \(label) は置き換えに対応していないため、起動しません。"),
      into: &skipReasons)
  }

  private static func transport(
    _ object: [String: HarnessJSONValue]
  ) -> Result<HarnessMCPServerReview.Transport, HarnessExtensionDiagnostic> {
    guard let rawType = object["type"] else {
      switch (object["command"] != nil, object["url"] != nil) {
      case (true, false): return .success(.stdio)
      case (false, true): return .success(.http)
      case (true, true):
        return .failure(
          .error(.unsupportedMCPField("url"), "キー「command」と「url」は同時に指定できません。"))
      case (false, false):
        return .failure(
          .error(.missingRequiredKey("command"), "キー「command」または「url」が必要です。"))
      }
    }
    guard let type = rawType.stringValue else {
      return .failure(.error(.typeMismatch(key: "type"), "キー「type」は文字列である必要があります。"))
    }
    switch type {
    case "stdio": return .success(.stdio)
    case "streamable-http", "http": return .success(.http)
    default:
      let label = HarnessExtensionDiagnostic.safeLabel(type)
      return .failure(
        .warning(.unsupportedMCPTransport(type), "接続方式「\(label)」には対応していないため、起動しません。"))
    }
  }
}
