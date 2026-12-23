import Foundation

/// `{{...}}` を含む文字列。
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

  /// `text` に `{{...}}` があるか。書き誤って読めないものも、あるとみなす。展開しない場所と、値を書けない場所の検査に使う。文字列の
  /// `contains` は書記素クラスタ単位で比べ、直前の文字と結合した `{{` を見つけないので、展開と同じ読み取りで調べる。
  static func isEmbedded(in text: String) -> Bool {
    guard let template = try? JobTemplate(text) else { return true }
    return template.segments.contains { segment in
      if case .value = segment { true } else { false }
    }
  }

  /// 展開した文字列。値の無い参照を空文字にすると、`git push` の宛先のように、別の意味の指定として動く。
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

  /// 全体が 1 つの `{{...}}` なら、その値を種類のまま返す。それ以外は展開した文字列。
  func value(_ values: JobValues) throws(ExpressionValueError) -> JSONValue {
    guard segments.count == 1, case .value(let node) = segments[0] else {
      return .string(try text(values))
    }
    return try Self.value(node, values)
  }

  /// 並びの中に置いた値は、元より深くなる。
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
