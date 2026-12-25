import Foundation
import TreeSitter

final class SyntaxQuery: @unchecked Sendable {
  let raw: OpaquePointer
  let captureNames: [String]
  private let predicates: [[QueryPredicate]]
  let settings: [[String: String]]

  init?(language: LanguagePointer, source: Data) {
    var errorOffset: UInt32 = 0
    var errorType = TSQueryErrorNone
    let query = source.withUnsafeBytes { bytes in
      ts_query_new(
        language.raw, bytes.bindMemory(to: CChar.self).baseAddress, UInt32(bytes.count),
        &errorOffset, &errorType)
    }
    guard let query else { return nil }
    let names = (0..<ts_query_capture_count(query)).map { Self.captureName(query, $0) }
    var predicates: [[QueryPredicate]] = []
    var settings: [[String: String]] = []
    for pattern in 0..<ts_query_pattern_count(query) {
      guard let parsed = Self.parse(query, pattern: pattern, captureNames: names) else {
        ts_query_delete(query)
        return nil
      }
      predicates.append(parsed.predicates)
      settings.append(parsed.settings)
    }
    raw = query
    captureNames = names
    self.predicates = predicates
    self.settings = settings
  }

  deinit {
    ts_query_delete(raw)
  }

  func accepts(_ match: TSQueryMatch, text: (TSNode) -> String) -> Bool {
    let predicates = predicates[Int(match.pattern_index)]
    guard !predicates.isEmpty else { return true }
    let captures = UnsafeBufferPointer(start: match.captures, count: Int(match.capture_count))
    return predicates.allSatisfy { predicate in
      captures.allSatisfy { capture in
        !predicate.names(capture.index) || predicate.accepts(text(capture.node))
      }
    }
  }

  private static func captureName(_ query: OpaquePointer, _ id: UInt32) -> String {
    var length: UInt32 = 0
    return String(cString: ts_query_capture_name_for_id(query, id, &length))
  }

  private static func stringValue(_ query: OpaquePointer, _ id: UInt32) -> String {
    var length: UInt32 = 0
    return String(cString: ts_query_string_value_for_id(query, id, &length))
  }

  private static func parse(
    _ query: OpaquePointer, pattern: UInt32, captureNames: [String]
  ) -> (predicates: [QueryPredicate], settings: [String: String])? {
    var count: UInt32 = 0
    guard let steps = ts_query_predicates_for_pattern(query, pattern, &count), count > 0 else {
      return ([], [:])
    }
    var predicates: [QueryPredicate] = []
    var settings: [String: String] = [:]
    var arguments: [TSQueryPredicateStep] = []
    for step in UnsafeBufferPointer(start: steps, count: Int(count)) {
      guard step.type == TSQueryPredicateStepTypeDone else {
        arguments.append(step)
        continue
      }
      defer { arguments = [] }
      guard let head = arguments.first, head.type == TSQueryPredicateStepTypeString else {
        continue
      }
      let rest = arguments.dropFirst()
      let captures = rest.filter { $0.type == TSQueryPredicateStepTypeCapture }.map(\.value_id)
      let strings = rest.filter { $0.type == TSQueryPredicateStepTypeString }.map {
        stringValue(query, $0.value_id)
      }
      switch stringValue(query, head.value_id) {
      case "eq?", "not-eq?":
        let negated = stringValue(query, head.value_id) == "not-eq?"
        predicates.append(QueryPredicate(captures: captures, test: .equals(strings, negated)))
      case "match?", "not-match?":
        guard let pattern = strings.first else { continue }
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let negated = stringValue(query, head.value_id) == "not-match?"
        predicates.append(QueryPredicate(captures: captures, test: .matches(regex, negated)))
      case "any-of?", "not-any-of?":
        guard let capture = captures.first else { continue }
        let negated = stringValue(query, head.value_id) == "not-any-of?"
        predicates.append(
          QueryPredicate(captures: [capture], test: .isAnyOf(Set(strings), negated)))
      case "set!":
        if captures.isEmpty, let key = strings.first {
          settings[key] = strings.count > 1 ? strings[1] : ""
        }
      default:
        continue
      }
    }
    return (predicates, settings)
  }
}

private struct QueryPredicate: Sendable {
  enum Test: Sendable {
    case equals([String], Bool)
    case matches(NSRegularExpression, Bool)
    case isAnyOf(Set<String>, Bool)
  }

  let captures: [UInt32]
  let test: Test

  func names(_ capture: UInt32) -> Bool {
    captures.isEmpty || captures.contains(capture)
  }

  func accepts(_ text: String) -> Bool {
    switch test {
    case .equals(let strings, let negated):
      return strings.allSatisfy { ($0 == text) != negated }
    case .matches(let regex, let negated):
      let range = NSRange(location: 0, length: text.utf16.count)
      return (regex.firstMatch(in: text, range: range) != nil) != negated
    case .isAnyOf(let strings, let negated):
      return strings.contains(text) != negated
    }
  }
}

final class HighlightQuery: Sendable {
  let query: SyntaxQuery
  let roles: [SyntaxRole?]
  let componentCounts: [Int]

  init(_ query: SyntaxQuery) {
    self.query = query
    roles = query.captureNames.map { CaptureRoleMap.role(for: $0) }
    componentCounts = query.captureNames.map { $0.components(separatedBy: ".").count }
  }
}

final class InjectionQuery: Sendable {
  struct Pattern: Sendable {
    let language: String?
    let combined: Bool
    let includesChildren: Bool
  }

  let query: SyntaxQuery
  let content: UInt32?
  let language: UInt32?
  let patterns: [Pattern]

  init(_ query: SyntaxQuery) {
    self.query = query
    content = query.captureNames.firstIndex(of: "injection.content").map { UInt32($0) }
    language = query.captureNames.firstIndex(of: "injection.language").map { UInt32($0) }
    patterns = query.settings.map { settings in
      Pattern(
        language: settings["injection.language"],
        combined: settings["injection.combined"] != nil,
        includesChildren: settings["injection.include-children"] != nil)
    }
  }
}

final class GrammarRules: Sendable {
  let grammar: Grammar
  let language: LanguagePointer
  let highlights: HighlightQuery
  let injections: InjectionQuery?

  init(grammar: Grammar, highlights: SyntaxQuery, injections: SyntaxQuery?) {
    self.grammar = grammar
    language = grammar.language
    self.highlights = HighlightQuery(highlights)
    self.injections = injections.map(InjectionQuery.init)
  }
}

struct QueryBounds {
  var range: Range<Int>
  var containing: Range<Int>?
}

final class QueryCursor {
  private let raw: OpaquePointer

  init() {
    raw = ts_query_cursor_new()
  }

  deinit {
    ts_query_cursor_delete(raw)
  }

  func matches(
    of query: SyntaxQuery, in node: TSNode, bounds: QueryBounds, text: (TSNode) -> String,
    each body: (TSQueryMatch) -> Void
  ) {
    let range = bounds.range
    ts_query_cursor_set_byte_range(raw, UInt32(range.lowerBound), UInt32(range.upperBound))
    if let containing = bounds.containing {
      ts_query_cursor_set_containing_byte_range(
        raw, UInt32(containing.lowerBound), UInt32(containing.upperBound))
    } else {
      ts_query_cursor_set_containing_byte_range(raw, 0, 0)
    }
    ts_query_cursor_exec(raw, query.raw, node)
    var match = TSQueryMatch()
    while ts_query_cursor_next_match(raw, &match) {
      if query.accepts(match, text: text) { body(match) }
    }
  }
}

extension QueryCursor {
  func collectHighlights(
    of placed: Placed, in piece: Range<Int>, clip: [Range<Int>], text: TextRope,
    into captures: inout [PaintedCapture]
  ) {
    let layer = placed.layer
    guard let tree = layer.tree,
      var bounds = placed.bytes(of: piece).map({ QueryBounds(range: $0) })
    else { return }
    if tree.hasError {
      let block = piece.lowerBound / SyntaxLayers.block * SyntaxLayers.block
      let lower = max(0, block - SyntaxLayers.margin - placed.origin)
      let upper = max(lower, block + SyntaxLayers.block + SyntaxLayers.margin - placed.origin)
      bounds.containing = (lower * 2)..<(upper * 2)
    }
    let highlights = layer.rules.highlights
    let layerStart =
      layer.includedRanges.first.map { placed.origin + Int($0.start_byte) / 2 } ?? placed.origin
    let grammar = Grammar.allCases.firstIndex(of: layer.rules.grammar) ?? 0
    matches(
      of: highlights.query, in: tree.root, bounds: bounds, text: { placed.text(of: $0, in: text) },
      each: { match in
        for capture in UnsafeBufferPointer(start: match.captures, count: Int(match.capture_count)) {
          guard let role = highlights.roles[Int(capture.index)] else { continue }
          let start = placed.origin + Int(ts_node_start_byte(capture.node)) / 2
          let end = placed.origin + Int(ts_node_end_byte(capture.node)) / 2
          let key = PaintedCapture.Key(
            depth: layer.depth, start: start,
            components: highlights.componentCounts[Int(capture.index)],
            pattern: Int(match.pattern_index), layerStart: layerStart, grammar: grammar,
            sequence: captures.count)
          var index = clip.partitioningIndex { $0.upperBound > start }
          while index < clip.count, clip[index].lowerBound < end {
            let range = max(start, clip[index].lowerBound)..<min(end, clip[index].upperBound)
            if !range.isEmpty {
              captures.append(PaintedCapture(key: key, range: range, role: role))
            }
            index += 1
          }
        }
      })
  }
}

struct PaintedCapture: Comparable {
  struct Key: Comparable {
    let depth: Int
    let start: Int
    let components: Int
    let pattern: Int
    let layerStart: Int
    let grammar: Int
    let sequence: Int

    static func < (lhs: Key, rhs: Key) -> Bool {
      let left = (lhs.depth, lhs.start, lhs.components, lhs.pattern, lhs.layerStart, lhs.grammar)
      let right = (rhs.depth, rhs.start, rhs.components, rhs.pattern, rhs.layerStart, rhs.grammar)
      return left != right ? left < right : lhs.sequence < rhs.sequence
    }
  }

  let key: Key
  let range: Range<Int>
  let role: SyntaxRole

  static func < (lhs: PaintedCapture, rhs: PaintedCapture) -> Bool { lhs.key < rhs.key }
  static func == (lhs: PaintedCapture, rhs: PaintedCapture) -> Bool { lhs.key == rhs.key }

  static func flatten(_ captures: [PaintedCapture]) -> [HighlightSpan] {
    var segments: [(range: Range<Int>, role: SyntaxRole)] = []
    for capture in captures.sorted() {
      let range = capture.range
      let first = segments.partitioningIndex { $0.range.upperBound > range.lowerBound }
      var last = first
      while last < segments.count, segments[last].range.lowerBound < range.upperBound { last += 1 }
      var replacement = [(range: range, role: capture.role)]
      if first < last, segments[first].range.lowerBound < range.lowerBound {
        replacement.insert(
          (segments[first].range.lowerBound..<range.lowerBound, segments[first].role), at: 0)
      }
      if first < last, segments[last - 1].range.upperBound > range.upperBound {
        replacement.append(
          (range.upperBound..<segments[last - 1].range.upperBound, segments[last - 1].role))
      }
      segments.replaceSubrange(first..<last, with: replacement)
    }
    var spans: [HighlightSpan] = []
    for segment in segments {
      if let last = spans.last, last.role == segment.role,
        NSMaxRange(last.range) == segment.range.lowerBound
      {
        spans[spans.count - 1] = HighlightSpan(
          range: NSRange(last.range.location..<segment.range.upperBound), role: last.role)
      } else {
        spans.append(HighlightSpan(range: NSRange(segment.range), role: segment.role))
      }
    }
    return spans
  }
}

extension Array {
  fileprivate func partitioningIndex(where predicate: (Element) -> Bool) -> Int {
    var low = 0
    var high = count
    while low < high {
      let middle = (low + high) / 2
      if predicate(self[middle]) { high = middle } else { low = middle + 1 }
    }
    return low
  }
}
