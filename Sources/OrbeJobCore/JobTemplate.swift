import Foundation

public struct JobTemplate: Equatable, Sendable {
  private enum Segment: Equatable, Sendable {
    case text(String)
    case value(JobExpression.Node)
  }

  private let segments: [Segment]

  init(_ text: String) throws(ExpressionSyntaxError) {
    let scalars = Array(text.unicodeScalars)
    var segments: [Segment] = []
    var plain = String.UnicodeScalarView()
    var index = 0
    while index < scalars.count {
      guard scalars[index...].starts(with: "{{".unicodeScalars) else {
        plain.append(scalars[index])
        index += 1
        continue
      }
      if !plain.isEmpty { segments.append(.text(String(plain))) }
      plain = String.UnicodeScalarView()
      var parser = ExpressionParser(scalars, at: index + 2)
      segments.append(.value(try parser.parsePlaceholder()))
      index = parser.index
    }
    if !plain.isEmpty { segments.append(.text(String(plain))) }
    self.segments = segments
  }

  static func isEmbedded(in text: String) -> Bool {
    guard let template = try? JobTemplate(text) else { return true }
    return template.segments.contains { segment in
      if case .value = segment { true } else { false }
    }
  }

  public func text(_ values: JobValues) throws(ExpressionValueError) -> String {
    var result = ""
    for segment in segments {
      switch segment {
      case .text(let text): result += text
      case .value(let node): result += try Self.value(node, values).embeddedText
      }
    }
    return result
  }

  func value(_ values: JobValues) throws(ExpressionValueError) -> JSONValue {
    guard segments.count == 1, case .value(let node) = segments[0] else {
      return .string(try text(values))
    }
    return try Self.value(node, values)
  }

  private static func value(
    _ node: JobExpression.Node, _ values: JobValues
  ) throws(ExpressionValueError) -> JSONValue {
    let value = try node.present(values)
    guard value.fits() else { throw .nestedTooDeep }
    return value
  }

  var references: [JobReference] {
    segments.flatMap { segment -> [JobReference] in
      guard case .value(let node) = segment else { return [] }
      return node.references
    }
  }
}

extension JSONCursor {
  func template() -> JobTemplate? {
    guard let text = string() else { return nil }
    do { return try JobTemplate(text) } catch {
      return fail("\(error.message); write {{'{{'}} for {{ itself")
    }
  }
}
