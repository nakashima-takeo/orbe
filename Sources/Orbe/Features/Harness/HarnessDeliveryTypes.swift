import Foundation

enum HarnessDeliveryKind: String, Codable, Equatable, Sendable {
  case human
  case skill
  case childDone
  case childFailed
  case childQuestion
  case fromParent
  case userAnswer
  case notice

  var isUserInput: Bool {
    switch self {
    case .human, .skill: true
    case .childDone, .childFailed, .childQuestion, .fromParent, .userAnswer, .notice: false
    }
  }

  var isRedeliverable: Bool {
    switch self {
    case .childDone, .childFailed, .childQuestion, .userAnswer: true
    case .human, .skill, .fromParent, .notice: false
    }
  }
}

struct HarnessDelivery: Codable, Equatable, Sendable {
  let kind: HarnessDeliveryKind
  let summary: String
  let shown: String
  let text: String
  var escapesCommands = false
  var plugin: HarnessPluginContext?
  var childEntryCount: Int?

  private enum CodingKeys: String, CodingKey { case kind, summary, shown, text, childEntryCount }
}

struct HarnessDeliveredItem: Codable, Equatable, Sendable {
  let kind: HarnessDeliveryKind
  let summary: String
  let shown: String
  let text: String?
  let childEntryCount: Int?

  init(
    kind: HarnessDeliveryKind, summary: String, shown: String, text: String? = nil,
    childEntryCount: Int? = nil
  ) {
    self.kind = kind
    self.summary = summary
    self.shown = shown
    self.text = text
    self.childEntryCount = childEntryCount
  }

  init(from delivery: HarnessDelivery) {
    self.kind = delivery.kind
    self.summary = delivery.summary
    self.shown = delivery.shown
    self.text = delivery.kind.isRedeliverable ? delivery.text : nil
    self.childEntryCount = delivery.childEntryCount
  }
}

enum HarnessEffortRecord: Equatable, Sendable {
  case desired(String)
  case reported(String)

  var value: String {
    switch self {
    case .desired(let value), .reported(let value): value
    }
  }

  var desired: String? {
    if case .desired(let value) = self { value } else { nil }
  }
}

extension HarnessEffortRecord {
  static func decode(
    from c: KeyedDecodingContainer<HarnessEntry.EntryCodingKeys>
  ) throws -> HarnessEffortRecord? {
    if let desired = try c.decodeIfPresent(String.self, forKey: .desiredEffort) {
      return .desired(desired)
    }
    return try c.decodeIfPresent(String.self, forKey: .effort).map(HarnessEffortRecord.reported)
  }

  func encode(to c: inout KeyedEncodingContainer<HarnessEntry.EntryCodingKeys>) throws {
    switch self {
    case .desired(let value): try c.encode(value, forKey: .desiredEffort)
    case .reported(let value): try c.encode(value, forKey: .effort)
    }
  }
}
